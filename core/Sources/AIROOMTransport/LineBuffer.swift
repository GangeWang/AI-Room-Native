import Foundation

/// Splits a stream into lines and refuses one that never ends.
struct LineBuffer {
    let limit: Int
    private var bytes = Data()

    init(limit: Int) { self.limit = limit }

    /// False when a line is longer than the limit; the peer is cut off then.
    mutating func append(_ chunk: some DataProtocol, _ handle: (Data) -> Void) -> Bool {
        bytes.append(contentsOf: chunk)
        while let newline = bytes.firstIndex(of: 0x0A) {
            guard newline - bytes.startIndex <= limit else { return false }
            let line = Data(bytes[bytes.startIndex..<newline])
            bytes.removeSubrange(bytes.startIndex...newline)
            handle(line)
        }
        return bytes.count <= limit
    }
}
