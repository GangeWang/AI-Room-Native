import Foundation

/// ImageIO reports a cut-off PNG or JPEG as complete and fills the missing
/// rows, so a decoded thumbnail proves nothing about the end of the file.
/// Walk the container instead: every declared block must fit in the data.
/// Whether the pixels inside can be decoded is left to the caller.
enum ImageContainer {
    static func isComplete(_ data: Data, mimeType: String) -> Bool {
        data.withUnsafeBytes { bytes in
            switch mimeType {
            case "image/png": png(bytes)
            case "image/jpeg": jpeg(bytes)
            case "image/gif": gif(bytes)
            case "image/webp": webp(bytes)
            default: true
            }
        }
    }

    private static func png(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var at = 8
        while at + 12 <= bytes.count {
            if bytes[at + 4..<at + 8].elementsEqual("IEND".utf8) { return true }
            at += 12 + bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
        }
        return false
    }

    /// An EXIF thumbnail carries its own end marker, so searching for FF D9 is
    /// not enough. Skip each segment by its length and only read scans byte by byte.
    private static func jpeg(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var at = 2
        while at + 1 < bytes.count {
            guard bytes[at] == 0xFF else { at += 1; continue } // scan data
            let marker = bytes[at + 1]
            switch marker {
            case 0xFF: at += 1 // padding before a marker
            case 0x00, 0x01, 0xD0...0xD8: at += 2 // escaped data and markers without a length
            case 0xD9: return true
            default:
                guard at + 3 < bytes.count else { return false }
                at += 2 + max(2, Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]))
            }
        }
        return false
    }

    /// A missing trailer after a whole frame still shows every pixel, and such files are common.
    private static func gif(_ bytes: UnsafeRawBufferPointer) -> Bool {
        func colorTable(_ flags: UInt8) -> Int { flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 7) + 1) }
        guard bytes.count >= 13 else { return false }
        var at = 13 + colorTable(bytes[10]), hasPixels = false
        // Graphic Control Extensions belong to the next image or plain text
        // block. A preceding complete frame cannot satisfy a pending control.
        var pendingControl = false
        while at < bytes.count {
            let isFrame = bytes[at] == 0x2C
            if isFrame {
                guard at + 9 < bytes.count else { return false }
                at += 11 + colorTable(bytes[at + 9]) // descriptor, colors, LZW code size
            } else if bytes[at] == 0x21 {
                guard at + 1 < bytes.count else { return false }
                switch bytes[at + 1] {
                case 0xF9: pendingControl = true
                case 0x01: pendingControl = false // plain text is a rendering block
                default: break // comments and application data do not render
                }
                at += 2
            } else {
                return hasPixels && !pendingControl // trailer, or padding after the last frame
            }
            // Sub-blocks end with a zero length.
            while true {
                guard at < bytes.count else { return false }
                let length = Int(bytes[at])
                at += 1 + length
                if length == 0 { break }
            }
            if isFrame {
                hasPixels = true
                pendingControl = false
            }
        }
        return at == bytes.count && hasPixels && !pendingControl
    }

    private static func webp(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard bytes.count >= 12 else { return false }
        return bytes[4..<8].reversed().reduce(0) { $0 << 8 | Int($1) } + 8 <= bytes.count
    }
}
