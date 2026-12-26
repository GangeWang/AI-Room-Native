import Foundation

/// Windows SpeechSynthesizer returns a RIFF file, not necessarily a 44-byte
/// fixed header. Read the declared chunks, allowing padding and metadata.
struct SpeechAudio: Sendable {
    let rate: Int
    let samples: [Int16]

    init?(wave: Data) {
        let bytes = [UInt8](wave)
        func short(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func word(_ at: Int) -> Int { short(at) | short(at + 2) << 16 }
        func tag(_ at: Int) -> String { String(decoding: bytes[at..<(at + 4)], as: UTF8.self) }

        guard bytes.count >= 12, tag(0) == "RIFF", tag(8) == "WAVE" else { return nil }
        let end = word(4) + 8
        guard end <= bytes.count else { return nil }
        var offset = 12, frequency: Int?, audio: Range<Int>?
        while offset + 8 <= end {
            let size = word(offset + 4), start = offset + 8
            guard start + size <= end else { return nil }
            switch tag(offset) {
            case "fmt ":
                guard frequency == nil, size >= 16, short(start) == 1, short(start + 2) == 1,
                      short(start + 12) == 2, short(start + 14) == 16 else { return nil }
                frequency = word(start + 4)
            case "data":
                guard audio == nil, size > 0, size % 2 == 0 else { return nil }
                audio = start..<(start + size)
            default: break
            }
            offset = start + size + size % 2
        }
        guard offset == end, let frequency, (8000...192_000).contains(frequency), let audio else { return nil }
        rate = frequency
        samples = stride(from: audio.lowerBound, to: audio.upperBound, by: 2).map { Int16(truncatingIfNeeded: short($0)) }
    }

    var window: Int { max(1, rate / 30) }

    /// RMS in playback order. Use LipSync.mouth for the same gate and curve
    /// as the other platform, including an all-silent clip.
    func levels() -> [Float] {
        stride(from: 0, to: samples.count, by: window).map { start in
            let chunk = samples[start..<min(samples.count, start + window)]
            let power = chunk.reduce(0.0) { $0 + Double($1) * Double($1) }
            return Float(sqrt(power / Double(chunk.count)))
        }
    }
}
