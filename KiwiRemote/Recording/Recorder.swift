import AVFoundation
import CoreMedia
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
/// - **M4A:** AAC-LC, mono, written via `AVAssetWriter` with
///   `movieFragmentInterval` (fragmented MP4 / fMP4 every 10 s). The AAC
///   encoder only accepts the MPEG-4 sampling rates (8000, 11025, 12000,
///   16000, 22050, 24000, 32000, 44100, 48000). A Kiwi's actual rate (e.g.
///   11998.987 or 12001.135 Hz) is within 0.2 % of 12000, so the file is
///   written at 12000 Hz with the samples as received: the 0.01 % speed
///   difference is inaudible and no resampler artefacts are added. If the
///   input rate is not within 0.2 % of a standard rate (e.g. a 20250 Hz
///   wideband Kiwi), an `AVAudioConverter` resamples to the next higher
///   standard rate. If the encoder refuses the chosen rate, the next higher
///   rates are tried (16000, 22050, 24000, 44100, 48000), with the converter;
///   if all fail, `start` throws.
///   Because fragments are flushed periodically, an M4A remains playable up to
///   the last completed fragment even if iOS kills the app while recording.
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

/// The open file (WAV via `AVAudioFile`, or fragmented M4A via `AVAssetWriter`)
/// plus, for M4A at a non-standard rate, a resampler. Only used on the
/// recorder's queue.
private final class RecordingSession {
    private enum Sink {
        case wav(AVAudioFile)
        case m4a(FragmentedM4AWriter)
    }

    let url: URL
    /// Rate of the samples we are fed, as an integer (e.g. 11999).
    let inputRate: Double

    private var sink: Sink?
    /// Float32 mono, non-interleaved, at `inputRate`.
    private let inputFormat: AVAudioFormat
    /// Float32 mono, non-interleaved, at the output file's sample rate.
    private let outputFormat: AVAudioFormat
    /// nil when the samples go straight into the sink.
    private let converter: AVAudioConverter?

    /// Standard AAC (MPEG-4) sampling rates, ascending.
    static let aacRates: [Double] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]
    /// Relative tolerance for writing samples at a nearby standard rate
    /// without resampling (11998.987 / 12001.135 vs 12000 is ~0.01 %).
    static let directTolerance = 0.002

    private init(url: URL, inputRate: Double, inputFormat: AVAudioFormat,
                 outputFormat: AVAudioFormat, sink: Sink, converter: AVAudioConverter?) {
        self.url = url
        self.inputRate = inputRate
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.sink = sink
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
                                outputFormat: file.processingFormat, sink: .wav(file), converter: nil)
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
                guard let outputFormat = AVAudioFormat(standardFormatWithSampleRate: fileRate, channels: 1) else {
                    throw RecorderError.unsupportedFormat
                }
                let writer = try FragmentedM4AWriter(url: url, format: outputFormat)
                let direct = abs(fileRate - rate) / rate <= directTolerance
                var converter: AVAudioConverter?
                if !direct {
                    guard let made = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                        writer.cancel()
                        throw RecorderError.conversionFailed("no converter from \(Int(rate)) to \(Int(fileRate)) Hz")
                    }
                    made.sampleRateConverterQuality = AVAudioQuality.high.rawValue
                    converter = made
                }
                return RecordingSession(url: url, inputRate: rate, inputFormat: inputFormat,
                                        outputFormat: outputFormat, sink: .m4a(writer), converter: converter)
            } catch {
                lastError = error
            }
        }
        try? FileManager.default.removeItem(at: url)
        throw RecorderError.encoderRejected(lastError?.localizedDescription ?? "no usable sample rate")
    }

    // MARK: Writing

    func write(_ samples: [Float]) throws {
        guard let sink else { return }
        if let converter {
            guard let input = Self.makeBuffer(samples, format: inputFormat) else {
                throw RecorderError.unsupportedFormat
            }
            try convert(input, with: converter, into: sink, endOfStream: false)
        } else {
            // Direct: the samples are taken as being at the file's rate.
            guard let buffer = Self.makeBuffer(samples, format: outputFormat) else {
                throw RecorderError.unsupportedFormat
            }
            try writeBuffer(buffer, to: sink)
        }
    }

    /// Drains the resampler (if any) and closes the file, finalizing the WAV
    /// header or the final M4A fragment. Safe to call twice.
    func finish() throws {
        guard let sink else { return }
        self.sink = nil
        var flushError: (any Error)?
        if let converter {
            do {
                try convert(nil, with: converter, into: sink, endOfStream: true)
            } catch {
                flushError = error
            }
        }
        switch sink {
        case .wav(let file):
            file.close()
        case .m4a(let writer):
            try writer.finish()
        }
        if let flushError {
            throw flushError
        }
    }

    private func writeBuffer(_ buffer: AVAudioPCMBuffer, to sink: Sink) throws {
        switch sink {
        case .wav(let file):
            try file.write(from: buffer)
        case .m4a(let writer):
            try writer.write(buffer)
        }
    }

    private func convert(_ input: AVAudioPCMBuffer?, with converter: AVAudioConverter,
                         into sink: Sink, endOfStream: Bool) throws {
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
                try writeBuffer(output, to: sink)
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

/// Writes mono AAC-LC into a fragmented M4A (`movieFragmentInterval = 10 s`),
/// so completed fragments remain playable on disk if iOS terminates the app.
/// Queue-confined (only touched on the recorder's serial queue).
private final class FragmentedM4AWriter {
    private static let fragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let timescale: CMTimeScale
    private var framesWritten: Int64 = 0

    init(url: URL, format: AVAudioFormat) throws {
        let rate = format.sampleRate
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: Self.bitRate(forSampleRate: rate),
        ]
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        writer.movieFragmentInterval = Self.fragmentInterval

        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: settings,
            sourceFormatHint: format.formatDescription
        )
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            throw RecorderError.encoderRejected("asset writer rejected audio input at \(Int(rate)) Hz")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw RecorderError.encoderRejected(writer.error?.localizedDescription ?? "couldn't start M4A writer")
        }
        writer.startSession(atSourceTime: .zero)

        self.writer = writer
        self.input = input
        self.timescale = CMTimeScale(Int32(rate.rounded()))
    }

    func write(_ buffer: AVAudioPCMBuffer) throws {
        guard buffer.frameLength > 0 else { return }
        if writer.status == .failed {
            throw writer.error ?? RecorderError.encoderRejected("M4A writer failed")
        }
        // Wait briefly if a fragment flush momentarily back-pressures the input.
        var waited = 0
        while !input.isReadyForMoreMediaData && writer.status == .writing && waited < 25 {
            Thread.sleep(forTimeInterval: 0.002)
            waited += 1
        }
        guard input.isReadyForMoreMediaData else {
            if let error = writer.error { throw error }
            return
        }
        let sampleBuffer = try makeSampleBuffer(from: buffer)
        guard input.append(sampleBuffer) else {
            throw writer.error ?? RecorderError.encoderRejected("couldn't append audio samples")
        }
        framesWritten += Int64(buffer.frameLength)
    }

    func finish() throws {
        guard writer.status == .writing else {
            if writer.status == .failed, let error = writer.error {
                throw error
            }
            return
        }
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting {
            semaphore.signal()
        }
        semaphore.wait()
        if writer.status == .failed {
            throw writer.error ?? RecorderError.encoderRejected("couldn't finalize M4A")
        }
    }

    func cancel() {
        writer.cancelWriting()
    }

    private func makeSampleBuffer(from buffer: AVAudioPCMBuffer) throws -> CMSampleBuffer {
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: timescale),
            presentationTimeStamp: CMTime(value: framesWritten, timescale: timescale),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: buffer.format.formatDescription,
            sampleCount: CMItemCount(buffer.frameLength),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr, let sampleBuffer else {
            throw RecorderError.conversionFailed("CMSampleBufferCreate status \(createStatus)")
        }
        let dataStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            bufferList: buffer.audioBufferList
        )
        guard dataStatus == noErr else {
            throw RecorderError.conversionFailed("CMSampleBufferSetDataBufferFromAudioBufferList status \(dataStatus)")
        }
        return sampleBuffer
    }

    /// Valid AAC-LC mono bit rate for Apple's encoder at `rate`.
    private static func bitRate(forSampleRate rate: Double) -> Int {
        switch rate {
        case ..<11_000: return 24_000
        case ..<16_000: return 32_000
        case ..<32_000: return 48_000
        default: return 64_000
        }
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
