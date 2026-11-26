/// Helpers for signed 16-bit PCM audio.
public enum PCM {

    /// Converts samples to `Float` by dividing by 32768, so `Int16.min`
    /// becomes -1.0 and `Int16.max` becomes 32767/32768.
    public static func floats(from samples: some Collection<Int16>) -> [Float] {
        var output: [Float] = []
        output.reserveCapacity(samples.count)
        for sample in samples {
            output.append(Float(sample) / 32768.0)
        }
        return output
    }

    /// Decodes big-endian signed 16-bit samples. An odd trailing byte is
    /// ignored.
    public static func int16BigEndian(_ bytes: some Collection<UInt8>) -> [Int16] {
        var output: [Int16] = []
        output.reserveCapacity(bytes.count / 2)
        var iterator = bytes.makeIterator()
        while let high = iterator.next(), let low = iterator.next() {
            output.append(Int16(bitPattern: (UInt16(high) << 8) | UInt16(low)))
        }
        return output
    }

    /// Decodes little-endian signed 16-bit samples. An odd trailing byte is
    /// ignored.
    public static func int16LittleEndian(_ bytes: some Collection<UInt8>) -> [Int16] {
        var output: [Int16] = []
        output.reserveCapacity(bytes.count / 2)
        var iterator = bytes.makeIterator()
        while let low = iterator.next(), let high = iterator.next() {
            output.append(Int16(bitPattern: (UInt16(high) << 8) | UInt16(low)))
        }
        return output
    }
}
