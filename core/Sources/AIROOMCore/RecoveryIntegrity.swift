import AIROOMFiles
import Foundation

/// Commitments to the immutable parts of a transaction. A missing manifest is
/// allowed only for compatibility with journals written before this field existed.
struct RecoveryIntegrity {
    let snapshots: WorkspaceSnapshots

    func capture(_ items: [URL]) throws -> [String: Data] {
        var result = [String: Data]()
        for url in items { result[url.lastPathComponent] = try digest(url) }
        return result
    }

    func verify(_ items: [URL], against expected: [String: Data]) throws {
        for url in items {
            guard let saved = expected[url.lastPathComponent], try digest(url) == saved else {
                throw WorkspaceError.unsafeFile(url.path)
            }
        }
        guard expected.count == items.count else { throw WorkspaceError.invalidPhase }
    }

    /// Prefix every node with its kind. Names cannot contain NUL and every
    /// child has a fixed-width digest, so child boundaries are unambiguous.
    private func digest(_ url: URL) throws -> Data {
        let stream = ContentHash.sha256Stream()
        switch try snapshots.inspect(url, receive: stream.update) {
        case .regular(let permissions):
            var header = Data("file:\(permissions ?? -1):".utf8)
            header.append(stream.finalize())
            return ContentHash.sha256(header)
        case .symbolicLink(let destination):
            return ContentHash.sha256(Data("link:\(destination)".utf8))
        case .directory(let names):
            stream.update(Data("directory:".utf8))
            for name in names.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
                stream.update(Data(name.utf8) + Data([0]))
                stream.update(try digest(url.appendingPathComponent(name, isDirectory: false)))
            }
            return stream.finalize()
        }
    }
}
