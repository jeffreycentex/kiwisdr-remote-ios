import ActivityKit
import Foundation

/// Starts, updates and ends the KiwiSDR Live Activity (Lock Screen and
/// Dynamic Island). Local updates only: no push tokens.
///
/// - `start` requests a new activity, then ends every other KiwiSDR activity
///   (one from an earlier `start`, or one left over from a crash). Does nothing if the user has turned Live
///   Activities off for the app.
/// - `update` is throttled: it sends immediately when the recording state,
///   status, frequency, mode, recording start or session deadline changed,
///   and otherwise (S-meter changes) at most once every 5 s. A throttled
///   state is not lost: it is sent when the 5 s are up.
/// - `end` ends the activity and dismisses it immediately.
///
/// Threading: main actor. ActivityKit calls are `async`; they run in one
/// serial chain of tasks so updates arrive in order. The tasks look the
/// activity up by id, so no `Activity` object crosses actors.
@MainActor
final class LiveActivityController {
    /// Minimum interval between S-meter-only updates while the app is active.
    static let throttleInterval: Duration = .seconds(5)
    /// The same while the app is in the background (Lock Screen showing).
    static let backgroundThrottleInterval: Duration = .seconds(30)
    /// Shown as stale (by the widget) if no update arrives for this long,
    /// e.g. if the app was killed.
    static let staleAfter: TimeInterval = 120

    private var activityID: String?
    private var lastSent: KiwiActivityAttributes.ContentState?
    private var lastSentAt: ContinuousClock.Instant?
    private var pending: KiwiActivityAttributes.ContentState?
    private var flushTask: Task<Void, Never>?
    /// The tail of the serial ActivityKit chain.
    private var sendChain: Task<Void, Never>?
    /// Watches the running activity's state so one ended by the user or the
    /// system clears `activityID`.
    private var stateTask: Task<Void, Never>?

    /// Set from the scene phase: S-meter-only updates are sent every 5 s
    /// while active, every 30 s otherwise.
    var isAppActive = true

    private var meterInterval: Duration {
        isAppActive ? Self.throttleInterval : Self.backgroundThrottleInterval
    }

    init() {}

    /// True while an activity started by this controller is running.
    var isActive: Bool { activityID != nil }

    func start(receiverName: String, state: KiwiActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // A running activity of ours is ended below with the stale ones.
        flushTask?.cancel()
        flushTask = nil

        let attributes = KiwiActivityAttributes(receiverName: receiverName)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
        let newID: String?
        do {
            let activity = try Activity<KiwiActivityAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            newID = activity.id
        } catch {
            // Too many activities, disabled in Settings, or the app is in
            // the background. Not worth an error in the UI.
            newID = nil
        }
        activityID = newID
        lastSent = newID == nil ? nil : state
        lastSentAt = newID == nil ? nil : ContinuousClock.now
        pending = nil
        watchState(of: newID)

        // End everything else of ours (stale ones from a previous run).
        enqueue {
            await Self.endAll(except: newID)
        }
    }

    func update(_ state: KiwiActivityAttributes.ContentState) {
        guard activityID != nil else { return }
        guard state != lastSent else {
            pending = nil
            return
        }
        let now = ContinuousClock.now
        let important = lastSent.map { Self.isImportantChange(from: $0, to: state) } ?? true
        let interval = meterInterval
        if important || lastSentAt.map({ now - $0 >= interval }) ?? true {
            send(state)
            return
        }
        // S-meter only, too soon: keep the latest and send it when allowed.
        pending = state
        guard flushTask == nil, let lastSentAt else { return }
        let delay = interval - (now - lastSentAt)
        flushTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return // cancelled: a newer send or end() took over
            }
            guard let self else { return }
            self.flushTask = nil
            if let pending = self.pending {
                self.send(pending)
            }
        }
    }

    func end() {
        flushTask?.cancel()
        flushTask = nil
        pending = nil
        lastSent = nil
        lastSentAt = nil
        stateTask?.cancel()
        stateTask = nil
        guard let id = activityID else { return }
        activityID = nil
        // Only this one: a `start` right after `end` must not lose its new
        // activity to this (later-running) task.
        enqueue {
            await Self.end(id: id)
        }
    }

    // MARK: - Sending

    private func send(_ state: KiwiActivityAttributes.ContentState) {
        guard let id = activityID else { return }
        flushTask?.cancel()
        flushTask = nil
        pending = nil
        lastSent = state
        lastSentAt = ContinuousClock.now
        let staleDate = Date().addingTimeInterval(Self.staleAfter)
        enqueue {
            await Self.update(id: id, state: state, staleDate: staleDate)
        }
    }

    /// Clears `activityID` when the activity `id` ends or is dismissed
    /// outside the app (the user swipes it away, the 8-hour limit, Settings),
    /// so the next `.streaming` can start a new one.
    private func watchState(of id: String?) {
        stateTask?.cancel()
        stateTask = nil
        guard let id else { return }
        stateTask = Task { [weak self] in
            let ended = await Self.waitUntilEnded(id: id)
            guard ended, !Task.isCancelled, let self, self.activityID == id else { return }
            self.activityID = nil
            self.flushTask?.cancel()
            self.flushTask = nil
            self.pending = nil
            self.lastSent = nil
            self.lastSentAt = nil
            self.stateTask = nil
        }
    }

    /// Runs `operation` after every earlier ActivityKit call has finished.
    private func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        let previous = sendChain
        sendChain = Task {
            await previous?.value
            await operation()
        }
    }

    private static func isImportantChange(
        from old: KiwiActivityAttributes.ContentState,
        to new: KiwiActivityAttributes.ContentState
    ) -> Bool {
        old.isRecording != new.isRecording
            || old.statusText != new.statusText
            || old.frequencyText != new.frequencyText
            || old.modeText != new.modeText
            || old.recordingStartedAt != new.recordingStartedAt
            || old.sessionEndsAt != new.sessionEndsAt
            || old.reconnectAt != new.reconnectAt
    }

    // MARK: - ActivityKit (off the main actor)

    private nonisolated static func update(
        id: String,
        state: KiwiActivityAttributes.ContentState,
        staleDate: Date
    ) async {
        guard let activity = Activity<KiwiActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        await activity.update(ActivityContent(state: state, staleDate: staleDate))
    }

    /// True once the activity reports `.ended` or `.dismissed`; false if it
    /// can't be found or the wait was cancelled.
    private nonisolated static func waitUntilEnded(id: String) async -> Bool {
        guard let activity = Activity<KiwiActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return false
        }
        for await state in activity.activityStateUpdates {
            if state == .ended || state == .dismissed {
                return true
            }
        }
        return false
    }

    private nonisolated static func end(id: String) async {
        for activity in Activity<KiwiActivityAttributes>.activities where activity.id == id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private nonisolated static func endAll(except keepID: String?) async {
        for activity in Activity<KiwiActivityAttributes>.activities where activity.id != keepID {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
