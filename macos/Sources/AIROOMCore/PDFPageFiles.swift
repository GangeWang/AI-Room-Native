import AIROOMFiles
import Foundation

/// A turn may read an existing attachment, but only owns its newly created folder.
protocol PDFPageFiles: Sendable {
    func createDirectory() throws -> URL
    func readSource(_ url: URL) throws -> Data
    func writePage(_ data: Data, to url: URL) throws
    func removeDirectory(_ url: URL) throws
}

typealias LocalPDFPageFiles = AIROOMFiles.LocalPDFPageFiles
extension LocalPDFPageFiles: PDFPageFiles {}
