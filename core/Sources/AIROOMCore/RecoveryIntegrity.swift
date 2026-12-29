import AIROOMFiles
import Foundation

/// Commitments to the immutable parts of a transaction. A missing manifest is
/// allowed only for compatibility with journals written before this field existed.
struct RecoveryIntegrity {
    let snapshots: WorkspaceSnapshots

    #if os(Windows)
    /// Use a separate commitment for data added to deletion backups. Existing
    /// content digests also identify receipts and older, byte-only journals.
    static func undoDetails(_ file: URL) throws -> Data {
        try details(file).digest
    }

    /// A mark installed with an addition belongs to the application only
    /// while it exactly matches the original receipt, including empty marks.
    static func addedDownload(_ file: URL) throws -> Data? {
        let value = try details(file)
        return value.marked ? value.digest : nil
    }

    /// The original receipt and the private version installed by the desk.
    /// A later work copy is not evidence of which attributes we installed.
    struct AddedDownload {
        let receipt: Data
        let installed: URL

        func matches(_ file: URL) throws -> Bool {
            let value = try details(file)
            if value.marked { return value.digest == receipt }
            switch value.attributes {
            case .none: return true
            case .ownerManaged: return false
            case .hiddenOnly:
                // Unblocking removes the mark, not Hidden. Verify the saved
                // mark and flags before treating Hidden as ours to remove.
                let original = try details(installed)
                return original.marked && original.attributes == .hiddenOnly && original.digest == receipt
            }
        }
    }

    private static func details(_ file: URL) throws
        -> (digest: Data, marked: Bool, attributes: WorkspaceRoot.UndoAttributes) {
        let stream = ContentHash.sha256Stream()
        let metadata = try workspaceIO { try WorkspaceRoot.readUndoMetadata(file, receive: stream.update) }
        return (stream.finalize(), metadata.marked, metadata.attributes)
    }

    static func checkUndoVersions(_ folder: URL, files: [String: URL]) throws {
        let manifest = folder.appendingPathComponent("undo-details.json")
        guard try TransactionFiles().entry(at: manifest) != nil else { return } // pre-download undo versions
        let data = try WorkspaceDirectory.readRegularFile(manifest).data
        let details = try JSONDecoder().decode([String: Data].self, from: data)
        guard Set(files.keys) == Set(details.keys) else { throw WorkspaceError.unsafeFile(folder.path) }
        for (path, file) in files where try undoDetails(file) != details[path] {
            throw WorkspaceError.unsafeFile(file.path)
        }
    }
    #endif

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
    func digest(_ url: URL) throws -> Data {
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
