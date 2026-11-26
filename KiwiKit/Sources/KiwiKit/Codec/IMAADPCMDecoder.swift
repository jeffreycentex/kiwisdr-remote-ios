/// A decoder for 4-bit IMA ADPCM, as described in the IMA Digital Audio Focus
/// and Technical Working Groups' "Recommended Practices for Enhancing Digital
/// Audio Compatibility in Multimedia Systems" (1992).
///
/// The decoder is a value type: copy it to snapshot its state. Each byte of
/// input holds two 4-bit codes; `nibbleOrder` says which one comes first.
public struct IMAADPCMDecoder: Sendable {

    /// The order in which the two 4-bit codes of a byte are decoded.
    public enum NibbleOrder: Sendable, Equatable {
        /// Bits 0-3 first, then bits 4-7.
        case lowFirst
        /// Bits 4-7 first, then bits 0-3.
        case highFirst
    }

    /// The order in which the two codes in each byte are decoded.
    public let nibbleOrder: NibbleOrder

    private var currentPredictor: Int32
    private var currentStepIndex: Int

    /// The last reconstructed sample.
    public var predictor: Int16 {
        Int16(truncatingIfNeeded: currentPredictor)
    }

    /// The current index into the step-size table, in `0...88`.
    public var stepIndex: Int {
        currentStepIndex
    }

    /// Creates a decoder.
    ///
    /// - Parameters:
    ///   - predictor: The initial predicted sample.
    ///   - stepIndex: The initial step-size index. Values outside `0...88`
    ///     are clamped.
    ///   - nibbleOrder: Which code of each byte is decoded first.
    public init(predictor: Int16 = 0, stepIndex: Int = 0, nibbleOrder: NibbleOrder = .lowFirst) {
        self.nibbleOrder = nibbleOrder
        self.currentPredictor = Int32(predictor)
        self.currentStepIndex = Self.clampIndex(stepIndex)
    }

    /// Sets the predictor and step index. The nibble order is unchanged.
    /// Step index values outside `0...88` are clamped.
    public mutating func reset(predictor: Int16 = 0, stepIndex: Int = 0) {
        currentPredictor = Int32(predictor)
        currentStepIndex = Self.clampIndex(stepIndex)
    }

    /// Decodes one 4-bit code (the low 4 bits of `nibble`) and returns the
    /// reconstructed sample.
    public mutating func decode(nibble: UInt8) -> Int16 {
        let code = Int(nibble & 0x0F)
        let step = Self.stepTable[currentStepIndex]

        var diff = step >> 3
        if code & 4 != 0 { diff += step }
        if code & 2 != 0 { diff += step >> 1 }
        if code & 1 != 0 { diff += step >> 2 }

        if code & 8 != 0 {
            currentPredictor -= diff
        } else {
            currentPredictor += diff
        }
        currentPredictor = min(max(currentPredictor, Int32(Int16.min)), Int32(Int16.max))

        currentStepIndex = Self.clampIndex(currentStepIndex + Self.indexTable[code])

        return Int16(truncatingIfNeeded: currentPredictor)
    }

    /// Decodes `bytes`, two samples per byte, and returns the samples.
    public mutating func decode(_ bytes: some Collection<UInt8>) -> [Int16] {
        var output: [Int16] = []
        decode(bytes, into: &output)
        return output
    }

    /// Decodes `bytes`, two samples per byte, and appends the samples to
    /// `output`.
    public mutating func decode(_ bytes: some Collection<UInt8>, into output: inout [Int16]) {
        output.reserveCapacity(output.count + bytes.count * 2)
        switch nibbleOrder {
        case .lowFirst:
            for byte in bytes {
                output.append(decode(nibble: byte & 0x0F))
                output.append(decode(nibble: byte >> 4))
            }
        case .highFirst:
            for byte in bytes {
                output.append(decode(nibble: byte >> 4))
                output.append(decode(nibble: byte & 0x0F))
            }
        }
    }

    // MARK: - Tables (IMA ADPCM standard)

    private static func clampIndex(_ index: Int) -> Int {
        min(max(index, 0), stepTable.count - 1)
    }

    /// Step-size index adjustments, indexed by the 4-bit code.
    private static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8,
    ]

    /// The 89 quantizer step sizes.
    private static let stepTable: [Int32] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
        19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
        130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
        5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
    ]
}
