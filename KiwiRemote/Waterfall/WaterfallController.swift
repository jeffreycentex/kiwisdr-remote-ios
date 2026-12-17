import CoreGraphics
import Foundation
import KiwiKit
import KiwiRemoteCore
import Network
import Observation

/// Runs the waterfall next to the audio session.
///
/// Lifecycle (spec §14.6: the waterfall is subordinate to audio):
/// - `RadioController` calls `attach(server:tunedKHz:settings:)` whenever
///   audio reaches streaming, and `detach(keepView:)` whenever the audio session is
///   torn down. A waterfall failure never touches audio.
/// - The waterfall only runs while it is visible (the Duo's inner display),
///   enabled, and either on Wi-Fi or allowed on cellular.
///
/// Rendering happens off the main actor in `WaterfallRenderer`; this class
/// only publishes the finished image and the frame's frequency axis.
@MainActor
@Observable
final class WaterfallController {

    enum Status: Equatable {
        case off
        case waiting
        case streaming
        case paused(String)
        case failed(String)

        var text: String? {
            switch self {
            case .off: return nil
            case .waiting: return "Starting waterfall…"
            case .streaming: return nil
            case .paused(let reason): return reason
            case .failed(let reason): return reason
            }
        }
    }

    private(set) var status: Status = .off
    /// Latest rendered waterfall (newest line at the top).
    private(set) var image: WaterfallImage?
    /// Frequency axis of the frames currently shown (displayed kHz).
    private(set) var axis: WaterfallAxis?
    /// What we asked the server to show.
    private(set) var viewport = WaterfallViewport(zoom: 0, centerKHz: 15_000)
    private(set) var info: WaterfallServerInfo?
    private(set) var isOnCellular = false
    private(set) var settings = WaterfallSettings()

    var maxZoom: Int { info?.maxZoom ?? 14 }
    var fullSpanKHz: Double { info?.fullSpanKHz ?? 30_000 }
    var offsetKHz: Double { info?.frequencyOffsetKHz ?? 0 }

    @ObservationIgnored private var server: KiwiServer?
    @ObservationIgnored private var lastServer: KiwiServer?
    @ObservationIgnored private var tunedKHz: Double = 10_000
    /// Where the card is on screen: true = Duo inner display, false = the
    /// single-column layout, nil = not on screen. Each placement has its own
    /// on/off switch in the settings.
    @ObservationIgnored private var visiblePlacement: Bool?
    @ObservationIgnored private var session: WaterfallSession?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    /// WaterfallSession doesn't retry by itself; while audio keeps
    /// streaming we try again with capped exponential backoff.
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retryAttempt = 0
    private static let initialRetryDelaySeconds = 10
    private static let maxRetryDelaySeconds = 60
    @ObservationIgnored private var framesTask: Task<Void, Never>?
    @ObservationIgnored private let renderer = WaterfallRenderer()
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    /// The user moved the view by hand: don't snap back to the band view on
    /// every small retune.
    @ObservationIgnored private var userMovedView = false

    init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let cellular = path.usesInterfaceType(.cellular)
                && !path.usesInterfaceType(.wifi)
                && !path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor [weak self] in
                self?.networkChanged(onCellular: cellular)
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "WaterfallController.path"))
    }

    isolated deinit {
        pathMonitor.cancel()
        retryTask?.cancel()
        eventsTask?.cancel()
        framesTask?.cancel()
    }

    /// Running or about to: the zoom buttons only make sense then.
    var isActive: Bool {
        status == .streaming || status == .waiting
    }

    // MARK: - Called by RadioController

    /// Audio is streaming from `server`. Starts (or keeps) the waterfall.
    func attach(server: KiwiServer, tunedKHz: Double, settings: WaterfallSettings) {
        // Compared with the last server, not the current one: a periodic
        // reset detaches and re-attaches the same receiver, and should keep
        // the user's view.
        let isNewServer = lastServer != server
        self.server = server
        lastServer = server
        self.tunedKHz = tunedKHz
        if isNewServer {
            retryAttempt = 0
            userMovedView = false
            info = nil
            viewport = WaterfallViewport.defaultView(forKHz: tunedKHz)
            // The renderer's history is cleared by the next session's frame
            // task before its first frame (no race with a detached reset).
            image = nil
            axis = nil
            stopSession()
        }
        apply(settings: settings)
    }

    /// The audio session ended or is reconnecting.
    /// - `keepView: true` (periodic reset, automatic reconnect): the same
    ///   receiver comes back, so keep the picture, zoom and position.
    /// - `keepView: false` (user disconnect, failure): forget them, so the
    ///   next connection, even to the same receiver, starts fresh from the
    ///   band around the tuned frequency.
    func detach(keepView: Bool) {
        server = nil
        retryAttempt = 0
        stopSession()
        status = .off
        if !keepView {
            lastServer = nil
            image = nil
            axis = nil
        }
    }

    /// The radio was retuned: keep the tuned frequency in view.
    func followTuning(kHz: Double) {
        tunedKHz = kHz
        let span = viewport.spanKHz(fullSpanKHz: fullSpanKHz)
        let low = viewport.centerKHz - span / 2
        let high = viewport.centerKHz + span / 2
        // Inside the middle 90 %: nothing to do.
        if kHz > low + span * 0.05, kHz < high - span * 0.05 { return }
        let next: WaterfallViewport
        if userMovedView {
            // Keep the user's zoom; recentre on the new frequency.
            next = WaterfallViewport(zoom: viewport.zoom, centerKHz: kHz)
                .clamped(fullSpanKHz: fullSpanKHz, offsetKHz: offsetKHz, maxZoom: maxZoom)
        } else {
            next = WaterfallViewport.defaultView(
                forKHz: kHz, fullSpanKHz: fullSpanKHz, offsetKHz: offsetKHz, maxZoom: maxZoom)
        }
        setViewport(next, byUser: false)
    }

    func apply(settings: WaterfallSettings) {
        let speedChanged = settings.effectiveSpeed(onCellular: isOnCellular)
            != self.settings.effectiveSpeed(onCellular: isOnCellular)
        self.settings = settings
        Task { await renderer.setLevels(auto: settings.autoLevels,
                                        floor: settings.floorDBm, ceiling: settings.ceilingDBm) }
        if speedChanged, let session {
            let speed = settings.effectiveSpeed(onCellular: isOnCellular)
            Task { await session.setSpeed(speed) }
        }
        reconcile()
    }

    // MARK: - Called by the view

    /// The card appeared (`onInnerDisplay` says which layout) or
    /// disappeared (`visible == false`).
    func setVisible(_ visible: Bool, onInnerDisplay: Bool) {
        let placement: Bool? = visible ? onInnerDisplay : nil
        // A disappear from the old layout can arrive after the appear in the
        // new one (fold / unfold); ignore it.
        if !visible, visiblePlacement != onInnerDisplay { return }
        guard placement != visiblePlacement else { return }
        visiblePlacement = placement
        reconcile()
    }

    /// Pan, zoom-button or band-reset result.
    func setViewport(_ next: WaterfallViewport, byUser: Bool) {
        let clamped = next.clamped(fullSpanKHz: fullSpanKHz, offsetKHz: offsetKHz, maxZoom: maxZoom)
        if byUser { userMovedView = true }
        guard clamped != viewport else { return }
        viewport = clamped
        if let session {
            // The session works in baseband kHz (spec §14.7 U-6).
            let center = clamped.centerKHz - offsetKHz
            Task { await session.setView(zoom: clamped.zoom, centerKHz: center) }
        }
    }

    var canZoomIn: Bool { viewport.zoom < maxZoom }
    var canZoomOut: Bool { viewport.zoom > 0 }

    /// One zoom step in (+1) or out (−1), keeping the tuned frequency at the
    /// same place on screen when it is in view (otherwise the centre).
    func zoom(by steps: Int) {
        let span = viewport.spanKHz(fullSpanKHz: fullSpanKHz)
        let fraction = span > 0 ? (tunedKHz - (viewport.centerKHz - span / 2)) / span : 0.5
        let anchor = (0...1).contains(fraction) ? fraction : 0.5
        let next = viewport.pinched(
            scale: steps > 0 ? 2 : 0.5,
            anchor: anchor,
            fullSpanKHz: fullSpanKHz,
            offsetKHz: offsetKHz,
            maxZoom: maxZoom
        )
        setViewport(next, byUser: true)
    }

    /// Back to the band around the tuned frequency.
    func resetView() {
        userMovedView = false
        setViewport(WaterfallViewport.defaultView(
            forKHz: tunedKHz, fullSpanKHz: fullSpanKHz, offsetKHz: offsetKHz, maxZoom: maxZoom),
            byUser: false)
    }

    // MARK: - Running or not

    private var pauseReason: String? {
        if let onInner = visiblePlacement, !settings.isShown(onInnerDisplay: onInner) {
            return "Waterfall off"
        }
        if isOnCellular && !settings.allowCellular { return "Waterfall paused on cellular" }
        return nil
    }

    private func reconcile() {
        guard let server, visiblePlacement != nil else {
            stopSession()
            status = server == nil ? .off : status
            return
        }
        if let reason = pauseReason {
            stopSession()
            status = .paused(reason)
            return
        }
        if session == nil {
            startSession(server: server)
        }
    }

    private func networkChanged(onCellular: Bool) {
        guard onCellular != isOnCellular else { return }
        let oldSpeed = settings.effectiveSpeed(onCellular: isOnCellular)
        isOnCellular = onCellular
        let newSpeed = settings.effectiveSpeed(onCellular: onCellular)
        if oldSpeed != newSpeed, let session {
            Task { await session.setSpeed(newSpeed) }
        }
        reconcile()
    }

    private func startSession(server: KiwiServer) {
        let session = WaterfallSession(
            server: server,
            zoom: viewport.zoom,
            centerKHz: viewport.centerKHz - offsetKHz,
            speed: settings.effectiveSpeed(onCellular: isOnCellular),
            compression: true
        )
        self.session = session
        status = .waiting

        let events = session.events
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self, self.session === session else { return }
                self.handle(event)
            }
        }

        let frames = session.frames
        let renderer = renderer
        framesTask = Task.detached(priority: .utility) { [weak self] in
            // Fresh history for every session, before its first frame.
            await renderer.reset()
            var lastPublish = ContinuousClock.now - .seconds(1)
            for await frame in frames {
                if Task.isCancelled { return }
                let geometry = await MainActor.run { [weak self] in
                    self.map { ($0.fullSpanKHz, $0.offsetKHz, $0.info?.calibrationDB ?? 0) }
                }
                guard let (fullSpan, offset, calibration) = geometry else { return }
                let axis = WaterfallAxis(
                    startKHz: frame.startKHz(fullSpanKHz: fullSpan) + offset,
                    spanKHz: frame.spanKHz(fullSpanKHz: fullSpan)
                )
                let rendered = await renderer.ingest(values: frame.values, axis: axis,
                                                     calibrationDB: calibration)
                // At most ~15 screen updates per second.
                let now = ContinuousClock.now
                guard now - lastPublish >= .milliseconds(66) else { continue }
                lastPublish = now
                guard let rendered else { continue }
                await MainActor.run { [weak self] in
                    guard let self, self.session === session else { return }
                    self.image = rendered
                    self.axis = axis
                    if self.status != .streaming { self.status = .streaming }
                }
            }
        }

        Task { await session.connect() }
    }

    private func handle(_ event: WaterfallEvent) {
        switch event {
        case .connecting:
            if status != .streaming { status = .waiting }
        case .ready(let info):
            retryAttempt = 0
            self.info = info
            // Now the real span, offset and zoom limit are known.
            let clamped = viewport.clamped(fullSpanKHz: info.fullSpanKHz,
                                           offsetKHz: info.frequencyOffsetKHz,
                                           maxZoom: info.maxZoom)
            if clamped != viewport { setViewport(clamped, byUser: false) }
        case .viewChanged:
            break // frames carry their own axis
        case .failed(let reason):
            status = .failed("Waterfall unavailable: \(reason)")
            stopSession(keepStatus: true)
            scheduleRetry()
        case .closed:
            if session != nil {
                status = .failed("Waterfall closed")
                stopSession(keepStatus: true)
                scheduleRetry()
            }
        }
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        let shift = min(retryAttempt, 4)
        let seconds = min(Self.initialRetryDelaySeconds << shift, Self.maxRetryDelaySeconds)
        retryAttempt += 1
        retryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch {
                return
            }
            guard let self, self.session == nil else { return }
            self.reconcile()
        }
    }

    private func stopSession(keepStatus: Bool = false) {
        if !keepStatus {
            retryTask?.cancel()
            retryTask = nil
        }
        eventsTask?.cancel()
        framesTask?.cancel()
        eventsTask = nil
        framesTask = nil
        if let old = session {
            session = nil
            Task { await old.disconnect() }
        }
        if !keepStatus, status == .streaming || status == .waiting {
            status = .off
        }
    }
}

/// A rendered waterfall bitmap. CGImage is immutable, so sharing it across
/// actors is safe.
struct WaterfallImage: @unchecked Sendable, Equatable {
    let cgImage: CGImage
    let generation: Int

    static func == (lhs: WaterfallImage, rhs: WaterfallImage) -> Bool {
        lhs.generation == rhs.generation
    }
}

/// Keeps the last `height` lines as RGBA pixels and turns them into an
/// image. A frame with a different axis or width clears the history (the
/// old lines would be at the wrong frequencies).
actor WaterfallRenderer {
    private let height = 240
    private var width = 0
    private var pixels: [UInt32] = []
    private var lastAxis: WaterfallAxis?
    private var generation = 0
    private var autoLevels = true
    private var manualMap = WaterfallColorMap()
    private var autoMap: WaterfallColorMap?

    func reset() {
        width = 0
        pixels = []
        lastAxis = nil
        autoMap = nil
    }

    func setLevels(auto: Bool, floor: Double, ceiling: Double) {
        autoLevels = auto
        manualMap = WaterfallColorMap(floorDBm: floor, ceilingDBm: ceiling)
    }

    func ingest(values: [UInt8], axis: WaterfallAxis, calibrationDB: Int) -> WaterfallImage? {
        guard !values.isEmpty else { return nil }
        if values.count != width || !Self.sameAxis(axis, lastAxis) {
            width = values.count
            pixels = [UInt32](repeating: WaterfallColorMap.palette[0], count: width * height)
        }
        lastAxis = axis

        let map: WaterfallColorMap
        if autoLevels {
            // Smooth the automatic floor so the picture doesn't flicker.
            let fresh = WaterfallColorMap.automatic(values: values, calibrationDB: calibrationDB)
            if let old = autoMap {
                let floor = old.floorDBm * 0.9 + fresh.floorDBm * 0.1
                autoMap = WaterfallColorMap(floorDBm: floor, ceilingDBm: floor + (fresh.ceilingDBm - fresh.floorDBm))
            } else {
                autoMap = fresh
            }
            map = autoMap ?? fresh
        } else {
            map = manualMap
        }

        // Scroll down one line, newest at the top.
        pixels.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            (base + width).update(from: base, count: width * (height - 1))
            for i in 0..<width {
                base[i] = map.rgba(value: values[i], calibrationDB: calibrationDB)
            }
        }

        generation += 1
        return makeImage().map { WaterfallImage(cgImage: $0, generation: generation) }
    }

    private func makeImage() -> CGImage? {
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            // Bytes in memory are R, G, B, A (see WaterfallColorMap.palette).
            // Opaque: the 4th byte is ignored (every palette entry is 0xFF).
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private static func sameAxis(_ a: WaterfallAxis, _ b: WaterfallAxis?) -> Bool {
        guard let b else { return false }
        return abs(a.startKHz - b.startKHz) < 1e-6 && abs(a.spanKHz - b.spanKHz) < 1e-6
    }
}
