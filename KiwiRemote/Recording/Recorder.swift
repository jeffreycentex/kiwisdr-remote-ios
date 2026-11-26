import AVFAudio
import Foundation
import KiwiKit
import KiwiRemoteCore

/// Records the Kiwi's mono audio to WAV (16-bit PCM) or M4A (AAC).
///
/// The recorder is fed the same `KiwiAudioBlock`s that go to `AudioOutput`,
/// at the Kiwi's native rate (about 12 kHz), before any local EQ, the same
/// as the desktop client.
///
/// ## Thread safety
///
/// `Recorder` is `@unchecked Sendable`. All recording state and every call
/// into `AVAudioFile` / `AVAudioConverter` is confined to one private serial
/// `DispatchQueue` (`queue`):
///
/// - `append(_:)` may be called from any thread or task. It only hops onto
///   the queue with `async`, so the audio consumer task never blocks.
/// - `start(...)` and `stop()` run synchronously on the queue (`sync`). Call
///   them from the main actor (or any thread other than `queue`). Blocks
///   appended before `stop()` are written before the file is closed.
/// - `isRecording`, `recordedSeconds` and `onError` are backed by a small
///   lock-protected snapshot, so reading them never waits for a write.
/// - `onError` is called on the recorder's queue; hop to the main actor
///   yourself.
///
/// ## Formats
///
/// - **WAV:** linear PCM, 16-bit, mono, at `Int(sampleRate.rounded())` Hz
///   (e.g. 11999 or 12001). Samples are written exactly as received, so the
///   file is the receiver's audio, bit for bit (after Int16 → Float → Int16).
/// - **M4A:** AAC-LC, mono. The AAC encoder only accepts the MPEG-4 sampling
///   rates (8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000).
///   A Kiwi's actual rate (e.g. 11998.987 or 12001.135 Hz) is within 0.2 % of
///   12000, so the file is written at 12000 Hz with the samples as received:
///   the 0.01 % speed difference is inaudible and no resampler artefacts are
///   added. If the input rate is not within 0.2 % of a standard rate (e.g. a
///   20250 Hz wideband Kiwi), an `AVAudioConverter` resamples to the next
///   higher standard rate. If the encoder refuses the chosen rate, the next
///   higher rates are tried (16000, 22050, 24000, 44100, 48000), with the
///   converter; if all fail, `start` throws.
///   An M4A is only playable after `stop()`: if the app is killed while
///   recording, the M4A is lost (no `moov` atom); a WAV keeps its audio but
///   may carry a wrong length in its header.
final class Recorder: @unchecked Sendable {

    // MARK: Any-thread state (lock-protected)

    private let queue = DispatchQueue(label: "org.jeffreyrandow.KiwiRemote.recorder", qos: .userInitiated)
    private let status = RecorderStatus()
    private let directory: URL

    // MARK: Queue-confined state (only touched on `queue`)

    private var session: RecordingSession?

    /// Documents/Recordings, created if needed. Visible in the Files app
    /// (with `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`)
    /// and included in backups.
    static func recordingsDirectory() throws -> URL {
        let documents = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = documents.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    init(directory: URL) {
        self.directory = directory
    }

    // MARK: - Public API

    /// True between a successful `start` and `stop()` (or a write error).
    var isRecording: Bool { status.isRecording }

    /// Seconds of input audio written so far (input frames / input rate).
    var recordedSeconds: Double { status.recordedSeconds }

    /// Called (on the recorder's queue) with a message when a write fails.
    /// The recording is stopped and the partial file is kept. Set before
    /// `start`.
    var onError: (@Sendable (String) -> Void)? {
        get { status.onError }
        set { status.onError = newValue }
    }

    /// Starts a new recording in the recordings directory and returns its
    /// URL. `fileName` should come from `RecordingName.make` (with
    /// extension); if a file with that name exists, "-2", "-3", … is added.
    /// `sampleRate` is the Kiwi's current rate (`KiwiAudioBlock.sampleRate`).
    /// Throws if already recording or if the file can't be created.
    func start(format: RecordingFormat, fileName: String, sampleRate: Double) throws -> URL {
        try queue.sync { () throws -> URL in
            guard session == nil else { throw RecorderError.alreadyRecording }
            guard sampleRate.isFinite, sampleRate >= 1000 else {
                throw RecorderError.invalidSampleRate(sampleRate)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = Self.uniqueURL(in: directory, fileName: fileName, format: format)
            let newSession: RecordingSession
            switch format {
            case .wav:
                newSession = try RecordingSession.wav(url: url, sampleRate: sampleRate)
            case .m4a:
                newSession = try RecordingSession.m4a(url: url, sampleRate: sampleRate)
            }
            session = newSession
            status.begin(inputRate: newSession.inputRate)
            return url
        }
    }

    /// Writes one block. Any thread; never blocks. Ignored when not recording.
    func append(_ block: KiwiAudioBlock) {
        guard !block.samples.isEmpty else { return }
        queue.async { [self] in
            write(block)
        }
    }

    /// Writes everything appended so far, finishes and closes the file and
    /// returns its URL (nil if not recording). Synchronous; call from the
    /// main actor, never from the recorder's queue.
    @discardableResult
    func stop() -> URL? {
        queue.sync { () -> URL? in
            guard let current = session else { return nil }
            session = nil
            status.end()
            do {
                try current.finish()
            } catch {
                status.onError?("Couldn't finish the recording: \(error.localizedDescription)")
            }
            return current.url
        }
    }

    // MARK: - Writing (queue)

    private func write(_ block: KiwiAudioBlock) {
        guard let current = session else { return }
        // If the Kiwi's rate changes by more than 1 Hz mid-recording (a
        // `sample_rate` update, or a reconnect to a different receiver), we
        // keep writing at the file's rate: resampling is out of scope. The
        // file then plays slightly fast or slow for that part.
        do {
            try current.write(block.samples)
            status.add(frames: block.samples.count)
        } catch {
            // Stop on the first error and keep what was written.
            session = nil
            status.end()
            try? current.finish()
            status.onError?("Recording stopped: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    private static func uniqueURL(in directory: URL, fileName: String, format: RecordingFormat) -> URL {
        // Strip only a real audio extension: "…_10000.000kHz_AM" has none.
        var base = fileName
        let existing = (fileName as NSString).pathExtension.lowercased()
        if RecordingFormat.allCases.contains(where: { $0.fileExtension == existing }) {
            base = (fileName as NSString).deletingPathExtension
        }
        if base.isEmpty { base = "recording" }
        let ext = format.fileExtension
        var candidate = directory.appendingPathComponent("\(base).\(ext)", isDirectory: false)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base)-\(counter).\(ext)", isDirectory: false)
            counter += 1
        }
        return candidate
    }
}

// MARK: - Errors

enum RecorderError: LocalizedError {
    case alreadyRecording
    case invalidSampleRate(Double)
    case unsupportedFormat
    case encoderRejected(String)
    case conversionFailed(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "A recording is already running."
        case .invalidSampleRate(let rate):
            return "Can't record at \(rate) Hz."
        case .unsupportedFormat:
            return "The audio format isn't supported for recording."
        case .encoderRejected(let detail):
            return "The AAC encoder couldn't be set up (\(detail))."
        case .conversionFailed(let detail):
            return "Audio conversion failed (\(detail))."
        }
    }
}

// MARK: - Status snapshot

/// Lock-protected values readable from any thread.
private final class RecorderStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var recording = false
    private var frames = 0
    private var inputRate: Double = 12_000
    private var errorHandler: (@Sendable (String) -> Void)?

    var isRecording: Bool {
        lock.lock()
        defer { lock.unlock() }
        return recording
    }

    var recordedSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return inputRate > 0 ? Double(frames) / inputRate : 0
    }

    var onError: (@Sendable (String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return errorHandler
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            errorHandler = newValue
        }
    }

    func begin(inputRate: Double) {
        lock.lock()
        defer { lock.unlock() }
        recording = true
        frames = 0
        self.inputRate = inputRate
    }

    func add(frames count: Int) {
        lock.lock()
        defer { lock.unlock() }
        frames += count
    }

    /// Keeps the frame count, so `recordedSeconds` still shows the final
    /// length after `stop()`.
    func end() {
        lock.lock()
        defer { lock.unlock() }
        recording = false
    }
}

// MARK: - One open file (queue-confined)

/// The open file plus, for M4A at a non-standard rate, a resampler. Only
/// used on the recorder's queue.
private final class RecordingSession {
    let url: URL
    /// Rate of the samples we are fed, as an integer (e.g. 11999).
    let inputRate: Double

    private var file: AVAudioFile?
    /// Float32 mono, non-interleaved, at `inputRate`.
    private let inputFormat: AVAudioFormat
    /// nil when the samples go straight into the file.
    private let converter: AVAudioConverter?

    /// Standard AAC (MPEG-4) sampling rates, ascending.
    static let aacRates: [Double] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]
    /// Relative tolerance for writing samples at a nearby standard rate
    /// without resampling (11998.987 / 12001.135 vs 12000 is ~0.01 %).
    static let directTolerance = 0.002

    private init(url: URL, inputRate: Double, inputFormat: AVAudioFormat,
                 file: AVAudioFile, converter: AVAudioConverter?) {
        self.url = url
        self.inputRate = inputRate
        self.inputFormat = inputFormat
        self.file = file
        self.converter = converter
    }

    // MARK: Factories

    static func wav(url: URL, sampleRate: Double) throws -> RecordingSession {
        let rate = Double(Int(sampleRate.rounded()))
        guard let inputFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw RecorderError.unsupportedFormat
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        // Processing format: Float32 mono at the same rate; AVAudioFile
        // converts Float32 → Int16 on write.
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        return RecordingSession(url: url, inputRate: rate, inputFormat: inputFormat,
                                file: file, converter: nil)
    }

    static func m4a(url: URL, sampleRate: Double) throws -> RecordingSession {
        let rate = Double(Int(sampleRate.rounded()))
        guard let inputFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw RecorderError.unsupportedFormat
        }

        // Candidates: a standard rate close enough to write directly, then
        // every higher standard rate (resampled). Lower rates would lose
        // audio bandwidth, so they are never used.
        var candidates: [Double] = []
        if let near = aacRates.first(where: { abs($0 - rate) / rate <= directTolerance }) {
            candidates.append(near)
        }
        for standard in aacRates where standard > rate && !candidates.contains(standard) {
            candidates.append(standard)
        }
        if candidates.isEmpty { candidates = [48_000] } // input above 48 kHz: downsample

        var lastError: (any Error)?
        for fileRate in candidates {
            // A failed attempt may leave an empty file behind.
            try? FileManager.default.removeItem(at: url)
            do {
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: fileRate,
                    AVNumberOfChannelsKey: 1,
                    // Quality rather than a fixed bit rate: the encoder picks
                    // a bit rate valid for this sample rate (a fixed one can
                    // be out of range at 12 kHz and make the encoder fail).
                    AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
                ]
                let file = try AVAudioFile(
                    forWriting: url,
                    settings: settings,
                    commonFormat: .pcmFormatFloat32,
                    interleaved: false
                )
                let direct = abs(fileRate - rate) / rate <= directTolerance
                var converter: AVAudioConverter?
                if !direct {
                    guard let made = AVAudioConverter(from: inputFormat, to: file.processingFormat) else {
                        throw RecorderError.conversionFailed("no converter from \(Int(rate)) to \(Int(fileRate)) Hz")
                    }
                    made.sampleRateConverterQuality = AVAudioQuality.high.rawValue
                    converter = made
                }
                return RecordingSession(url: url, inputRate: rate, inputFormat: inputFormat,
                                        file: file, converter: converter)
            } catch {
                lastError = error
            }
        }
        try? FileManager.default.removeItem(at: url)
        throw RecorderError.encoderRejected(lastError?.localizedDescription ?? "no usable sample rate")
    }

    // MARK: Writing

    func write(_ samples: [Float]) throws {
        guard let file else { return }
        if let converter {
            guard let input = Self.makeBuffer(samples, format: inputFormat) else {
                throw RecorderError.unsupportedFormat
            }
            try convert(input, with: converter, into: file, endOfStream: false)
        } else {
            // Direct: the samples are taken as being at the file's rate.
            guard let buffer = Self.makeBuffer(samples, format: file.processingFormat) else {
                throw RecorderError.unsupportedFormat
            }
            try file.write(from: buffer)
        }
    }

    /// Drains the resampler (if any) and closes the file, which writes the
    /// WAV header sizes / the M4A `moov` atom. Safe to call twice.
    func finish() throws {
        guard let file else { return }
        defer {
            file.close()
            self.file = nil
        }
        if let converter {
            try convert(nil, with: converter, into: file, endOfStream: true)
        }
    }

    private func convert(_ input: AVAudioPCMBuffer?, with converter: AVAudioConverter,
                         into file: AVAudioFile, endOfStream: Bool) throws {
        let outputFormat = file.processingFormat
        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let inputFrames = Double(input?.frameLength ?? 0)
        // Room for this block plus the converter's internal delay.
        let capacity = AVAudioFrameCount((inputFrames * ratio).rounded(.up)) + 1024
        let feed = ConverterFeed(input, endOfStream: endOfStream)

        // Loop until the converter wants more input than we have (or, at the
        // end, until it has flushed everything).
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                throw RecorderError.unsupportedFormat
            }
            var conversionError: NSError?
            let result = converter.convert(to: output, error: &conversionError) { _, outStatus in
                feed.next(outStatus)
            }
            if output.frameLength > 0 {
                try file.write(from: output)
            }
            switch result {
            case .haveData:
                // The output was full; more may be waiting. Guard against a
                // converter that reports data but produces none.
                if output.frameLength == 0 { return }
                continue
            case .inputRanDry, .endOfStream:
                return
            case .error:
                throw RecorderError.conversionFailed(conversionError?.localizedDescription ?? "unknown error")
            @unknown default:
                return
            }
        }
    }

    static func makeBuffer(_ samples: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let count = samples.count
        guard count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channels = buffer.floatChannelData else { return nil }
        let destination = channels[0]
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                destination.update(from: base, count: count)
            }
        }
        buffer.frameLength = AVAudioFrameCount(count)
        return buffer
    }
}

/// Hands one input buffer to `AVAudioConverter`'s input block, then reports
/// "no data now" (or "end of stream" when flushing). A class so the input
/// block, which may be treated as `@Sendable`, mutates no captured `var`.
/// Only used synchronously on the recorder's queue.
private final class ConverterFeed: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    private let endOfStream: Bool

    init(_ buffer: AVAudioPCMBuffer?, endOfStream: Bool) {
        self.buffer = buffer
        self.endOfStream = endOfStream
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if let pending = buffer {
            buffer = nil
            status.pointee = .haveData
            return pending
        }
        status.pointee = endOfStream ? .endOfStream : .noDataNow
        return nil
    }
}
