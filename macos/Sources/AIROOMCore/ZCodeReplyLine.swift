import Foundation

/// session/messages can echo every image in a conversation as a data URL.
/// The client reads text, tool plans and file metadata, never the echoed pixels.
/// Keep the normal JSON limit, even when the wire line is much larger.
struct ZCodeReplyLine {
    private static let urlKey = Data(#""url":""#.utf8)
    private static let image = urlKey + Data("data:image".utf8)
    // JSON permits both "/" and "\/". Include the separator in the suffix so
    // the overlap also covers a read ending between the backslash and slash.
    private static let encodings = ["png", "jpeg", "gif", "webp"].flatMap { type in
        ["/", #"\/"#].map { Data("\($0)\(type);base64,".utf8) }
    }
    private static let overlap = image.count + (encodings.map(\.count).max() ?? 0) - 1
    private static let quote: UInt8 = 0x22
    private var json = Data()
    private var skipping = false
    private var ignored = 0

    mutating func append(_ chunk: Data, endOfLine: Bool) throws -> Data? {
        // Only rescan the overlap where a prefix could straddle two reads.
        let prefix = Self.image
        var start = skipping ? json.count : max(0, json.count - Self.overlap)
        json.append(chunk)
        while start < json.count {
            if !skipping {
                guard let match = json.range(of: prefix, in: start..<json.count) else { break }
                guard Self.encodings.contains(where: { json[match.upperBound...].starts(with: $0) }) else {
                    start = match.upperBound
                    continue
                }
                // Leave an empty URL and preserve the closing quote. A base64
                // data URL cannot contain a quote within its payload.
                start = match.lowerBound + Self.urlKey.count
                skipping = true
                ignored = 0
            }
            let end = json[start...].firstIndex(of: Self.quote)
            let until = end ?? json.endIndex
            ignored += until - start
            // ZCode 4.2 hydrates at most 20 MiB per image URL.
            guard ignored <= 20 * 1024 * 1024 else { throw Self.tooLarge }
            json.removeSubrange(start..<until)
            guard end != nil else { break }
            skipping = false
            start += 1
        }
        guard json.count <= 16 * 1024 * 1024 else { throw Self.tooLarge }
        guard endOfLine else { return nil }
        defer { self = Self() }
        return json
    }

    private static let tooLarge = NativeCLIError.processFailed("ZCode 回傳的單筆訊息過大，請改用新話題或分批附檔。")
}
