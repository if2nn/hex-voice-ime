import Foundation

/// 16-bit mono PCM brought down to 16 kHz for the network: WebKit captures at 44.1 or 48 kHz,
/// three times what speech recognition uses. Each output sample is the mean of the input
/// samples it spans (a box filter), carried across chunks, so any input rate works.
nonisolated struct PCMDownsampler: Sendable {
    static let targetRate: Double = 16_000

    let inputRate: Double
    let outputRate: Double
    private let step: Double
    private var position: Double = 0
    private var sum: Int = 0
    private var count: Int = 0

    init(inputRate: Double) {
        self.inputRate = inputRate
        outputRate = inputRate > Self.targetRate ? Self.targetRate : inputRate
        step = inputRate / outputRate
    }

    mutating func process(_ data: Data) -> Data {
        guard step > 1 else { return data }
        var output = Data(capacity: Int(Double(data.count) / step) + 2)
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for sample in samples {
                sum += Int(Int16(littleEndian: sample))
                count += 1
                position += 1
                if position >= step {
                    position -= step
                    var mean = Int16(clamping: sum / count).littleEndian
                    withUnsafeBytes(of: &mean) { output.append(contentsOf: $0) }
                    sum = 0
                    count = 0
                }
            }
        }
        return output
    }
}

nonisolated enum WAVFile {
    /// A 16-bit mono WAV file's header for `byteCount` bytes of samples.
    static func header(sampleRate: Int, byteCount: Int) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(byteCount))
        return data
    }
}
