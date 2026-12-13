import Foundation

/// session/messages can echo every image as a data URL. Keep the original JSON
/// bytes except for echoed pixels. The app server still parses the result.
struct ZCodeReplyLine {
    private static let key = Array("url".utf8)
    private static let headers = ["png", "jpeg", "gif", "webp"].map { Array("data:image/\($0);base64,".utf8) }
    private static let quote: UInt8 = 0x22
    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d
    }
    private static let tooLarge = NativeCLIError.processFailed("ZCode 回傳的單筆訊息過大，請改用新話題或分批附檔。")

    private enum State { case outside, key, colon, value, header, text, image }
    private var state = State.outside
    private var json = Data()
    private var token = ASCIIJSONToken()
    private var headerStart = 0
    private var ignored = 0
    private var escaped = false

    mutating func append(_ chunk: Data, endOfLine: Bool) throws -> Data? {
        var i = chunk.startIndex
        while i < chunk.endIndex {
            switch state {
            case .outside:
                let end = chunk[i...].firstIndex(of: Self.quote) ?? chunk.endIndex
                json.append(chunk[i..<end])
                i = end
                if i < chunk.endIndex {
                    // A top-level string or a string after ':' is a value, even
                    // if it happens to be "url" at the end of the line.
                    let previous = json.last { !Self.isWhitespace($0) }
                    state = previous == 0x7b || previous == 0x2c ? .key : .text
                    json.append(Self.quote)
                    i += 1
                }
            case .key, .header:
                match(chunk[i])
                i += 1
            case .colon, .value:
                let byte = chunk[i]
                switch byte {
                case _ where Self.isWhitespace(byte): break
                case 0x3a where state == .colon: state = .value
                case Self.quote where state == .value:
                    state = .header
                    headerStart = json.count + 1
                default:
                    state = .outside
                    continue
                }
                json.append(byte)
                i += 1
            case .text, .image:
                let end = closingQuote(in: chunk[i...]) ?? chunk.endIndex
                if state == .image {
                    ignored += end - i
                    guard ignored <= 20 * 1024 * 1024 else { throw Self.tooLarge }
                } else {
                    json.append(chunk[i..<end])
                }
                i = end
                if i < chunk.endIndex {
                    json.append(Self.quote)
                    i += 1
                    state = .outside
                }
            }
        }
        // readLoop strips physical LF separators. At an unfinished "url" member
        // the LF is whitespace, not the end of a JSON reply.
        let continues = endOfLine && (state == .colon || state == .value)
        if continues { json.append(0x0a) }
        // A partial header is bounded and may still be removed on the next read.
        let retained = state == .header && !endOfLine ? headerStart : json.count
        guard retained <= 16 * 1024 * 1024 else { throw Self.tooLarge }
        guard endOfLine && !continues else { return nil }
        defer { self = Self() }
        return json
    }

    /// Only a complete string followed by a colon can introduce an image URL.
    /// Decode a bounded candidate for comparison without rewriting the key.
    private mutating func match(_ byte: UInt8) {
        json.append(byte)
        switch token.consume(byte) {
        case .pending: return
        case .end:
            state = state == .key && token.bytes == Self.key ? .colon : .outside
        case .other:
            state = .text
        case .character:
            if state == .key {
                if Self.key.starts(with: token.bytes) { return }
                state = .text
            } else if Self.headers.contains(where: { $0.starts(with: token.bytes) }) {
                // Every supported header ends at its only comma.
                guard token.bytes.last == 0x2c else { return }
                ignored = json.count - headerStart
                json.removeLast(ignored)
                state = .image
            } else {
                state = .text
            }
        }
        token = ASCIIJSONToken()
    }

    /// Scan long strings in ranges. A quote is escaped only after an odd run
    /// of backslashes, including any run carried over from the previous read.
    private mutating func closingQuote(in bytes: Data) -> Int? {
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(of: Self.quote) ?? bytes.endIndex
            var p = end
            while p > start, bytes[p - 1] == 0x5c { p -= 1 }
            if p != start { escaped = false }
            if !(end - p).isMultiple(of: 2) { escaped.toggle() }
            guard end < bytes.endIndex else { return nil }
            if !escaped { return end }
            escaped = false
            start = end + 1
        }
        return nil
    }
}

/// Only ASCII characters can match "url" or the supported image headers.
private struct ASCIIJSONToken {
    enum Step { case pending, character, end, other }
    private(set) var bytes: [UInt8] = []
    private var escaping = false
    private var digits = 0
    private var scalar = 0

    mutating func consume(_ byte: UInt8) -> Step {
        if digits > 0 {
            let hex: UInt8
            switch byte {
            case 48...57: hex = byte - 48
            case 65...70: hex = byte - 55
            case 97...102: hex = byte - 87
            default: return .other
            }
            scalar = scalar * 16 + Int(hex)
            digits -= 1
            guard digits == 0 else { return .pending }
            guard scalar < 128 else { return .other }
            bytes.append(UInt8(scalar))
        } else if escaping {
            escaping = false
            if byte == 0x75 {
                digits = 4
                scalar = 0
                return .pending
            }
            guard byte == 0x2f else { return .other }
            bytes.append(byte)
        } else if byte == 0x5c {
            escaping = true
            return .pending
        } else if byte == 0x22 {
            return .end
        } else {
            bytes.append(byte)
        }
        return .character
    }
}
