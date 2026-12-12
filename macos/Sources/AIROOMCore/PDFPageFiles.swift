import Foundation

/// A turn may read an existing attachment, but only owns its newly created folder.
protocol PDFPageFiles: Sendable {
    func createDirectory() throws -> URL
    func readSource(_ url: URL) throws -> Data
    func writePage(_ data: Data, to url: URL) throws
    func removeDirectory(_ url: URL) throws
}

struct LocalPDFPageFiles: PDFPageFiles {
    private let root: URL

    init(root: URL = FileManager.default.temporaryDirectory) { self.root = root }

    func createDirectory() throws -> URL {
        let directory = root.appendingPathComponent("airoom-pdf-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    func readSource(_ url: URL) throws -> Data {
        try Data(contentsOf: url, options: .mappedIfSafe)
    }

    func writePage(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .withoutOverwriting)
    }

    func removeDirectory(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }
}
