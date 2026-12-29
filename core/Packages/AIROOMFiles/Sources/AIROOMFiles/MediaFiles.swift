import Foundation

public enum MediaFiles {
    public enum ImageRead: Sendable, Equatable {
        case tooLarge
        case bytes(Data)
    }

    /// Reject an oversized file before opening it. Recheck a reused picker URL
    /// and cap the read in case the file grows after checking its attributes.
    public static func readReference(_ url: URL, maximumBytes: Int) throws -> ImageRead? {
        guard maximumBytes >= 0, maximumBytes < Int.max else { throw CocoaError(.fileReadCorruptFile) }
        var current = try FileAccessPath.url(url)
        current.removeAllCachedResourceValues()
        let info = try current.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize else { return nil }
        guard size <= maximumBytes else { return .tooLarge }
        let handle = try FileHandle(forReadingFrom: current)
        defer { try? handle.close() }
        return .bytes(try handle.read(upToCount: maximumBytes + 1) ?? Data())
    }

    /// Only called after the caller has resolved the URL and checked the store root.
    public static func readGenerated(_ file: URL, maximumBytes: Int) -> ImageRead? {
        guard let file = try? FileAccessPath.url(file) else { return nil }
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { return nil }
        guard (values?.fileSize ?? .max) <= maximumBytes else { return .tooLarge }
        guard let read = try? Data(contentsOf: file), !read.isEmpty else { return nil }
        return .bytes(read)
    }

    /// A ZCode turn only reads a regular private copy. Never follow a link.
    public static func readAttachment(_ url: URL, maximumBytes: Int) throws -> Data {
        let url = try FileAccessPath.url(url)
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink == false,
              let size = attributes.fileSize, size <= maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
}

public struct LocalPDFPageFiles: Sendable {
    private let root: URL

    public init(root: URL = FileManager.default.temporaryDirectory) { self.root = root }

    public func createDirectory() throws -> URL {
        let directory = try FileAccessPath.ordinary(root).appendingPathComponent("airoom-pdf-\(UUID())", isDirectory: true)
        try TransactionFiles().createPrivateDirectory(directory)
        // Codex receives paths rooted here. Only writePage needs the I/O spelling.
        return directory
    }

    public func readSource(_ url: URL) throws -> Data {
        try Data(contentsOf: FileAccessPath.url(url), options: .mappedIfSafe)
    }

    public func writePage(_ data: Data, to url: URL) throws {
        try data.write(to: FileAccessPath.url(url), options: .withoutOverwriting)
    }

    public func removeDirectory(_ url: URL) throws {
        try TransactionFiles().removeDirectory(FileAccessPath.ordinary(url))
    }
}
