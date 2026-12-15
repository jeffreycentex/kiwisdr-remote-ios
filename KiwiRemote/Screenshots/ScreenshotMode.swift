#if DEBUG
import AVFoundation
import Foundation
import KiwiKit
import KiwiRemoteCore

/// Screenshot mode for App Store and README screenshots. Debug builds only:
/// none of this is compiled into a Release (App Store) build.
///
/// `TOOLS/screenshots.sh` launches the app with these arguments; you can also
/// set them in the Xcode scheme (Run › Arguments):
/// - `-KiwiScreenshots YES`: use separate settings (your real settings are
///   not touched), connect at launch, and add three sample recordings if the
///   Recordings folder is empty.
/// - `-KiwiScreenshotAddress host:port` (default `10.0.99.161:8073`),
///   `-KiwiScreenshotFrequency kHz` (default 7074), `-KiwiScreenshotMode`
///   (`usb`, `lsb`, `am`, … default `usb`).
/// - `-KiwiScreenshotScreen name`: open a screen after connecting: `listen`
///   (default), `finder`, `dsp`, `quicktune`, `recordings`, or `connection`
///   (Duo inner display and iPad only).
/// - `-KiwiScreenshotWaterfall YES`: also show the waterfall in the
///   single-column layout (it is off there by default).
enum ScreenshotMode {
    private static var arguments: UserDefaults { .standard }

    static var isEnabled: Bool {
        arguments.bool(forKey: "KiwiScreenshots")
    }

    static var screen: String {
        arguments.string(forKey: "KiwiScreenshotScreen") ?? "listen"
    }

    /// A controller with screenshot settings, connecting at once.
    @MainActor
    static func makeController() -> RadioController {
        let defaults = UserDefaults(suiteName: "KiwiScreenshots") ?? .standard
        let store = SettingsStore(defaults: defaults, key: "screenshotReceiverSettings")
        var settings = ReceiverSettings()
        settings.address = arguments.string(forKey: "KiwiScreenshotAddress") ?? "10.0.99.161:8073"
        settings.frequencyKHz = arguments.object(forKey: "KiwiScreenshotFrequency") != nil
            ? arguments.double(forKey: "KiwiScreenshotFrequency") : 7_074
        if let wire = arguments.string(forKey: "KiwiScreenshotMode"), let mode = KiwiMode(wireName: wire) {
            settings.mode = mode
        } else {
            settings.mode = .usb
        }
        settings.waterfall.showOnOuterScreen = arguments.bool(forKey: "KiwiScreenshotWaterfall")
        // Fastest lines (about 20/s) so the waterfall is full within seconds.
        settings.waterfall.speed = 4
        store.save(settings)

        let radio = RadioController(store: store)
        makeSampleRecordings()
        Task { await radio.connect() }
        return radio
    }

    /// Three short, quiet recordings so the Recordings screen isn't empty.
    private static func makeSampleRecordings() {
        guard let directory = try? Recorder.recordingsDirectory() else { return }
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        guard existing.isEmpty else { return }
        let now = Date()
        let samples: [(minutesAgo: Double, kHz: Double, mode: KiwiMode, format: RecordingFormat, seconds: Double)] = [
            (35, 7_074, .usb, .wav, 6),
            (190, 10_000, .am, .m4a, 8),
            (1_500, 14_230, .usb, .m4a, 5),
        ]
        for sample in samples {
            let name = RecordingName.make(
                date: now.addingTimeInterval(-sample.minutesAgo * 60),
                frequencyKHz: sample.kHz,
                mode: sample.mode,
                receiverName: nil,
                format: sample.format
            )
            writeNoise(to: directory.appendingPathComponent(name), format: sample.format, seconds: sample.seconds)
        }
    }

    private static func writeNoise(to url: URL, format: RecordingFormat, seconds: Double) {
        let rate = 12_000.0
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        let fileSettings: [String: Any]
        switch format {
        case .wav:
            fileSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
        case .m4a:
            fileSettings = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 1,
            ]
        }
        let frames = AVAudioFrameCount(rate * seconds)
        guard let file = try? AVAudioFile(forWriting: url, settings: fileSettings),
              let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: frames),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = frames
        for i in 0..<Int(frames) {
            channel[i] = Float.random(in: -0.02...0.02)
        }
        try? file.write(from: buffer)
    }
}
#endif
