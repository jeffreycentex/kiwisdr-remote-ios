import AVFAudio
import Observation
import SwiftUI

/// Lists the recordings in Documents/Recordings, newest first: name, date,
/// size and duration. Tap a row to play or pause it, swipe to delete (with a
/// confirmation), share with the share button. Playback stops when the view
/// disappears.
///
/// Independent of `RadioController`. Pass `activeRecording` (the URL
/// `Recorder.start` returned) to mark the file that is still being written:
/// it can't be played or deleted until the recording stops.
struct RecordingsView: View {
    var activeRecording: URL?

    @State private var items: [RecordingItem] = []
    @State private var loadError: String?
    @State private var hasLoaded = false
    @State private var pendingDelete: RecordingItem?
    @State private var player = RecordingPlayer()

    init(activeRecording: URL? = nil) {
        self.activeRecording = activeRecording
    }

    var body: some View {
        List {
            if let message = player.errorMessage ?? loadError {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            ForEach(items) { item in
                let isActive = Self.sameFile(item.url, activeRecording)
                RecordingRow(
                    item: item,
                    isActive: isActive,
                    isPlaying: player.isPlaying && Self.sameFile(player.currentURL, item.url),
                    toggle: { player.toggle(item.url) }
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !isActive {
                        Button(role: .destructive) {
                            pendingDelete = item
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .overlay {
            if hasLoaded && items.isEmpty && loadError == nil {
                ContentUnavailableView(
                    "No Recordings",
                    systemImage: "waveform",
                    description: Text("Recordings you make while listening appear here and in the Files app.")
                )
            }
        }
        .navigationTitle("Recordings")
        .task(id: activeRecording) { await reload() }
        .refreshable { await reload() }
        .onDisappear { player.stop() }
        .confirmationDialog(
            "Delete this recording?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { item in
            Button("Delete", role: .destructive) {
                delete(item)
            }
            Button("Cancel", role: .cancel) {
                pendingDelete = nil
            }
        } message: { item in
            Text(item.name)
        }
    }

    // MARK: - Actions

    private func reload() async {
        let result = await Task.detached(priority: .userInitiated) {
            RecordingLibrary.load()
        }.value
        switch result {
        case .success(let loaded):
            items = loaded
            loadError = nil
        case .failure(let error):
            items = []
            loadError = "Couldn't read the recordings folder: \(error.localizedDescription)"
        }
        hasLoaded = true
    }

    private func delete(_ item: RecordingItem) {
        pendingDelete = nil
        if Self.sameFile(player.currentURL, item.url) {
            player.stop()
        }
        do {
            try FileManager.default.removeItem(at: item.url)
            items.removeAll { $0.id == item.id }
        } catch {
            loadError = "Couldn't delete \(item.name): \(error.localizedDescription)"
        }
    }

    private static func sameFile(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b else { return false }
        return a.standardizedFileURL.path == b.standardizedFileURL.path
    }
}

// MARK: - Row

private struct RecordingRow: View {
    let item: RecordingItem
    let isActive: Bool
    let isPlaying: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.title2)
                        .foregroundStyle(isActive ? Color.red : Color.accentColor)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.subheadline)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(detail)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(Color.primary)
            .disabled(isActive)
            .accessibilityLabel(item.name)
            .accessibilityValue(detail)
            .accessibilityHint(isActive ? "Recording in progress" : (isPlaying ? "Double-tap to pause" : "Double-tap to play"))

            ShareLink(item: item.url) {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(.borderless)
            .disabled(isActive)
            .accessibilityLabel("Share \(item.name)")
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        if isActive { return "record.circle" }
        return isPlaying ? "pause.circle.fill" : "play.circle.fill"
    }

    private var detail: String {
        var parts: [String] = [item.date.formatted(date: .abbreviated, time: .shortened)]
        if isActive {
            parts.append("Recording…")
        } else if let seconds = item.durationSeconds {
            parts.append(Self.durationText(seconds))
        }
        parts.append(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
        return parts.joined(separator: " · ")
    }

    /// "4:05" or "1:02:03".
    private static func durationText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Model

struct RecordingItem: Identifiable, Sendable, Equatable {
    var url: URL
    var name: String
    var date: Date
    var size: Int64
    /// nil if the file can't be read as audio (e.g. an unfinished M4A).
    var durationSeconds: Double?
    var id: String { url.path }
}

enum RecordingLibrary {
    static let audioExtensions: Set<String> = ["wav", "m4a"]

    /// Reads the recordings directory, newest first. Blocking; call off the
    /// main actor.
    static func load() -> Result<[RecordingItem], any Error> {
        do {
            let directory = try Recorder.recordingsDirectory()
            let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )
            var items: [RecordingItem] = []
            for url in urls where audioExtensions.contains(url.pathExtension.lowercased()) {
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard values?.isRegularFile ?? true else { continue }
                let date = values?.creationDate ?? values?.contentModificationDate ?? .distantPast
                let size = Int64(values?.fileSize ?? 0)
                items.append(RecordingItem(
                    url: url,
                    name: url.lastPathComponent,
                    date: date,
                    size: size,
                    durationSeconds: duration(of: url)
                ))
            }
            items.sort { $0.date > $1.date }
            return .success(items)
        } catch {
            return .failure(error)
        }
    }

    static func duration(of url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.fileFormat.sampleRate
        guard rate > 0 else { return nil }
        return Double(file.length) / rate
    }
}

// MARK: - Player

/// One `AVAudioPlayer` at a time. Main actor; the delegate callbacks hop back
/// to it.
@MainActor
@Observable
final class RecordingPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var currentURL: URL?
    private(set) var isPlaying = false
    private(set) var errorMessage: String?

    @ObservationIgnored private var player: AVAudioPlayer?

    /// Plays `url`, or pauses / resumes it if it is the current file.
    func toggle(_ url: URL) {
        Task { await toggleAsync(url) }
    }

    private func toggleAsync(_ url: URL) async {
        errorMessage = nil
        if let player, currentURL == url {
            if player.isPlaying {
                player.pause()
                isPlaying = false
            } else {
                await Self.activateSession()
                isPlaying = player.play()
            }
            return
        }
        stop()
        do {
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.delegate = self
            await Self.activateSession()
            newPlayer.prepareToPlay()
            guard newPlayer.play() else {
                errorMessage = "Couldn't play \(url.lastPathComponent)."
                return
            }
            player = newPlayer
            currentURL = url
            isPlaying = true
        } catch {
            errorMessage = "Couldn't open \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func stop() {
        player?.stop()
        player?.delegate = nil
        player = nil
        currentURL = nil
        isPlaying = false
    }

    /// `.playback` so recordings are audible with the ring switch on silent.
    /// The session is deliberately not deactivated afterwards: live radio
    /// audio (`AudioOutput`) shares it.
    /// Runs off the main thread: these calls can block (Xcode's
    /// "AVAudioSession hang risk").
    private nonisolated static func activateSession() async {
        await Task.detached {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, options: [])
            try? session.setActive(true)
        }.value
    }

    // MARK: AVAudioPlayerDelegate (called on an arbitrary thread)

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            self?.playerFinished(finished)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let finished = ObjectIdentifier(player)
        let message = error?.localizedDescription ?? "decode error"
        Task { @MainActor [weak self] in
            self?.playerFinished(finished)
            self?.errorMessage = "Playback failed: \(message)"
        }
    }

    private func playerFinished(_ id: ObjectIdentifier) {
        guard let player, ObjectIdentifier(player) == id else { return }
        stop()
    }
}

#Preview {
    NavigationStack {
        RecordingsView()
    }
}
