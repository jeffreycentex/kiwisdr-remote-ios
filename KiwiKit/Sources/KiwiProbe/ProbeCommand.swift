import Foundation
import KiwiKit

/// Live check of KiwiKit against a real receiver: connects with
/// `KiwiSession`, records a few seconds of audio to a WAV file, and prints the
/// session's events and a summary.
///
///     swift run kiwikit-probe 10.0.99.161:8073
///     swift run kiwikit-probe newbraunfels.proxy.kiwisdr.com:8073 --freq 7074 --mode usb
///     KIWI_PASSWORD=secret swift run kiwikit-probe kiwi.example.net:8073 --no-compression
///
/// macOS command-line tools are not subject to App Transport Security, so
/// plain `ws://` receivers work here without any exception.
@main
struct ProbeCommand {
    static func main() async {
        let options: Options
        do {
            options = try Options.parse(Array(CommandLine.arguments.dropFirst()))
        } catch {
            printError("\(error)\n\n\(Options.usage)")
            exit(2)
        }
        exit(await run(options))
    }

    static func run(_ options: Options) async -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        guard let server = KiwiServer(
            address: options.address,
            password: environment["KIWI_PASSWORD"],
            exemptionPassword: environment["KIWI_EXEMPTION_PASSWORD"],
            identityName: "kiwikit-probe"
        ) else {
            printError("Invalid receiver address: \(options.address)")
            return 2
        }
        let session = KiwiSession(
            server: server,
            configuration: KiwiSessionConfiguration(compression: options.compression)
        )
        do {
            try await session.tune(frequencyKHz: options.frequencyKHz, mode: options.mode)
        } catch {
            printError("Tune failed: \(error)")
            return 2
        }

        let start = ContinuousClock.now
        log(start, "Connecting to \(server) (\(server.useTLS ? "wss" : "ws")), "
            + "\(options.frequencyKHz) kHz \(options.mode), compression \(options.compression ? "on" : "off")")
        await session.connect()

        let outcome = await withTaskGroup(of: Outcome.self) { group -> Outcome in
            group.addTask {
                for await event in session.events {
                    ProbeCommand.log(start, ProbeCommand.describe(event))
                    if case .stateChanged(.disconnected(reason: .failed(let error))) = event {
                        return .fatal(error)
                    }
                }
                return .eventsEnded
            }
            group.addTask {
                .audio(await ProbeCommand.collect(session.audio, seconds: options.seconds))
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(options.seconds + 20))
                return .timedOut
            }
            var result: Outcome = .eventsEnded
            while let next = await group.next() {
                if case .eventsEnded = next { continue }
                result = next
                break
            }
            group.cancelAll()
            return result
        }

        let remote = await session.remoteAddress
        let requested = await session.frequencyHz
        let tuned = await session.tunedFrequencyHz
        await session.disconnect()
        log(start, "Disconnected")

        switch outcome {
        case .fatal(let error):
            printError("FAILED: \(error)")
            return 1
        case .timedOut:
            printError("FAILED: no complete recording within \(Int(options.seconds + 20)) s")
            return 1
        case .eventsEnded:
            printError("FAILED: session ended unexpectedly")
            return 1
        case .audio(let capture):
            return report(capture, options: options, remote: remote, requestedHz: requested, tunedHz: tuned)
        }
    }

    // MARK: - Audio

    static func collect(_ stream: AsyncStream<KiwiAudioBlock>, seconds: Double) async -> Capture {
        var capture = Capture()
        for await block in stream {
            capture.add(block, at: ContinuousClock.now)
            if block.sampleRate > 0, Double(capture.samples.count) >= seconds * block.sampleRate {
                break
            }
        }
        return capture
    }

    static func report(_ capture: Capture, options: Options, remote: String?, requestedHz: Int, tunedHz: Int?) -> Int32 {
        guard !capture.samples.isEmpty, let first = capture.firstAt, let last = capture.lastAt else {
            printError("FAILED: no audio received")
            return 1
        }
        let wallSeconds = seconds(last - first)
        let rate = Int(capture.sampleRate.rounded())
        let wav = WAV.make(samples: capture.samples, sampleRate: rate)
        do {
            try wav.write(to: URL(fileURLWithPath: options.output))
        } catch {
            printError("FAILED: could not write \(options.output): \(error)")
            return 1
        }

        var sumSquares = 0.0
        var peak = 0
        for sample in capture.samples {
            let value = Double(sample)
            sumSquares += value * value
            peak = max(peak, abs(Int(sample)))
        }
        let rms = (sumSquares / Double(capture.samples.count)).squareRoot()
        let perBlock = capture.samples.count / max(1, capture.blocks)
        // Samples that arrived after the first block, over the time they took.
        let measuredRate = wallSeconds > 0
            ? Double(capture.samples.count - capture.firstBlockSamples) / wallSeconds
            : 0

        print("")
        print("Summary")
        print("  Remote address    \(remote ?? "unknown")")
        print("  Frequency         requested \(khz(requestedHz)), tuned \(tunedHz.map(khz) ?? "unknown")")
        print("  Sample rate       \(String(format: "%.6f", capture.sampleRate)) Hz reported, "
            + "\(String(format: "%.0f", measuredRate)) Hz measured over \(String(format: "%.2f", wallSeconds)) s")
        print("  Blocks            \(capture.blocks) (\(perBlock) samples each), sequence gaps \(capture.sequenceGaps), "
            + "sequences \(capture.firstSequence.map { "\($0)" } ?? "-")...\(capture.lastSequence.map { "\($0)" } ?? "-")")
        print("  S-meter           \(String(format: "%.1f", capture.rssiMin)) to \(String(format: "%.1f", capture.rssiMax)) dBm, "
            + "ADC overflow in \(capture.overflows) blocks")
        print("  Level             RMS \(String(format: "%.0f", rms)), peak \(peak) (of 32767)")
        print("  WAV               \(options.output): \(capture.samples.count) samples, \(rate) Hz, 16-bit mono")

        var problems: [String] = []
        if capture.sequenceGaps > 0 { problems.append("sequence gaps") }
        if rms < 1 { problems.append("silent audio") }
        if peak >= 32767 { problems.append("clipping") }
        if measuredRate > 0, abs(measuredRate - capture.sampleRate) / capture.sampleRate > 0.15 {
            problems.append("arrival rate differs from the reported sample rate by more than 15%")
        }
        if problems.isEmpty {
            print("\nPASS")
            return 0
        }
        print("\nCHECK: " + problems.joined(separator: ", "))
        return 3
    }

    // MARK: - Output helpers

    static func describe(_ event: KiwiEvent) -> String {
        switch event {
        case .stateChanged(let state):
            return "state: \(state)"
        case .serverMessage(let key, let value):
            return "server: \(key)=\(value)"
        case .frequencyClamped(let requestedHz, let tunedHz):
            return "clamped: requested \(khz(requestedHz)), tuned \(khz(tunedHz))"
        case .error(let error):
            return "error: \(error)"
        }
    }

    static func log(_ start: ContinuousClock.Instant, _ text: String) {
        print(String(format: "[%7.3f] ", seconds(ContinuousClock.now - start)) + text)
    }

    static func printError(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    static func khz(_ hz: Int) -> String {
        String(format: "%.3f kHz", Double(hz) / 1000)
    }
}

enum Outcome: Sendable {
    case audio(Capture)
    case fatal(KiwiError)
    case timedOut
    case eventsEnded
}

struct Capture: Sendable {
    var samples: [Int16] = []
    var sampleRate = 0.0
    var blocks = 0
    var firstBlockSamples = 0
    var sequenceGaps = 0
    var firstSequence: UInt32?
    var lastSequence: UInt32?
    var rssiMin = Double.infinity
    var rssiMax = -Double.infinity
    var overflows = 0
    var firstAt: ContinuousClock.Instant?
    var lastAt: ContinuousClock.Instant?

    mutating func add(_ block: KiwiAudioBlock, at time: ContinuousClock.Instant) {
        if firstAt == nil {
            firstAt = time
            firstBlockSamples = block.samples.count
            firstSequence = block.sequence
        }
        lastAt = time
        blocks += 1
        sampleRate = block.sampleRate
        if let previous = lastSequence, block.sequence != previous &+ 1 {
            sequenceGaps += 1
        }
        lastSequence = block.sequence
        rssiMin = min(rssiMin, block.rssiDBm)
        rssiMax = max(rssiMax, block.rssiDBm)
        if block.adcOverflow { overflows += 1 }
        samples.reserveCapacity(samples.count + block.samples.count)
        for value in block.samples {
            let scaled = max(-32768, min(32767, (value * 32768).rounded()))
            samples.append(Int16(scaled))
        }
    }
}

enum WAV {
    /// A canonical 44-byte-header PCM WAV file, 16-bit mono.
    static func make(samples: [Int16], sampleRate: Int) -> Data {
        var data = Data()
        let dataBytes = UInt32(samples.count * 2)
        func append32(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func append16(_ value: UInt16) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append32(36 + dataBytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append32(16)
        append16(1)                          // PCM
        append16(1)                          // mono
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate * 2))     // byte rate
        append16(2)                          // block align
        append16(16)                         // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append32(dataBytes)
        data.reserveCapacity(data.count + samples.count * 2)
        for sample in samples {
            append16(UInt16(bitPattern: sample))
        }
        return data
    }
}

struct Options: Sendable {
    var address = ""
    var frequencyKHz = 10_000.0
    var mode: KiwiMode = .am
    var seconds = 10.0
    var compression = true
    var output = "kiwikit-probe.wav"

    static let usage = """
        Usage: kiwikit-probe <host[:port] | http(s)://host[:port]> [options]
          --freq <kHz>         frequency (default 10000, WWV)
          --mode <mode>        usb, lsb, am, amn, amw, fmn (default am)
          --seconds <s>        audio to record (default 10)
          --no-compression     ask the Kiwi for uncompressed audio
          --out <file.wav>     output file (default kiwikit-probe.wav)
        Passwords come from KIWI_PASSWORD and KIWI_EXEMPTION_PASSWORD.
        """

    struct ParseError: Error, CustomStringConvertible {
        let description: String
    }

    static func parse(_ arguments: [String]) throws -> Options {
        var options = Options()
        var index = 0
        func value(for flag: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw ParseError(description: "\(flag) needs a value") }
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--freq":
                let text = try value(for: argument)
                guard let kHz = Double(text), kHz > 0 else { throw ParseError(description: "Bad frequency: \(text)") }
                options.frequencyKHz = kHz
            case "--mode":
                let text = try value(for: argument).lowercased()
                guard let mode = KiwiMode.allCases.first(where: { "\($0)" == text }) else {
                    throw ParseError(description: "Bad mode: \(text)")
                }
                options.mode = mode
            case "--seconds":
                let text = try value(for: argument)
                guard let seconds = Double(text), seconds > 0, seconds <= 600 else {
                    throw ParseError(description: "Bad duration: \(text)")
                }
                options.seconds = seconds
            case "--no-compression":
                options.compression = false
            case "--out":
                options.output = try value(for: argument)
            case "-h", "--help":
                throw ParseError(description: "Live check of KiwiKit against a KiwiSDR.")
            default:
                if argument.hasPrefix("-") || !options.address.isEmpty {
                    throw ParseError(description: "Unexpected argument: \(argument)")
                }
                options.address = argument
            }
            index += 1
        }
        guard !options.address.isEmpty else { throw ParseError(description: "Missing receiver address") }
        return options
    }
}
