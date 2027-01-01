import AIROOMFiles
import Foundation

package enum WorkspaceTypeChange: LocalizedError {
    case fileToFolder(String)
    case folderToFile(String)

    package var errorDescription: String? {
        switch self {
        case .fileToFolder(let path): FailureNote.fileToFolder.text(path)
        case .folderToFile(let path): FailureNote.folderToFile.text(path)
        }
    }
}

/// A file-only diff cannot distinguish a deletion from replacing a file with
/// an empty folder. Collect folder names in the same privacy-checked walks.
/// Review and preview must still be able to show the full diff.
enum WorkspaceWriteInputs {
    typealias Files = [String: URL]

    private struct Folders {
        let root: URL
        private var names: [String: String] = [:]

        init(_ root: URL) { self.root = root }

        private func key(_ path: String) -> String {
            path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
        }

        mutating func insert(_ path: String) { names[key(path)] = path }

        func contains(_ path: String, using entries: TransactionFiles) throws -> Bool {
            guard let spelling = names[key(path)] else { return false }
            if spelling.utf8.elementsEqual(path.utf8) { return true }
            // Folding only identifies candidates. On a case-sensitive volume
            // the other spelling can be absent, a file, or a distinct folder.
            let item = root.appendingPathComponent(path, isDirectory: false)
            return try entries.entry(at: item)?.kind == .directory
        }
    }

    static func read(_ staging: WorkspaceStaging, from baseline: URL, to work: URL,
                     writing: Bool = true, entries: TransactionFiles = TransactionFiles()) throws -> (Files, Files) {
        // Reopening or inspecting an interrupted round must remain possible.
        guard writing else { return try (staging.inventory(baseline), staging.inventory(work)) }
        var oldFolders = Folders(baseline), newFolders = Folders(work)
        let before = try staging.inventory(baseline, onFolder: { oldFolders.insert($0) })
        let after = try staging.inventory(work, onFolder: { newFolders.insert($0) })
        for path in before.keys.sorted() where after[path] == nil {
            if try newFolders.contains(path, using: entries) { throw WorkspaceTypeChange.fileToFolder(path) }
        }
        for path in after.keys.sorted() where before[path] == nil {
            if try oldFolders.contains(path, using: entries) { throw WorkspaceTypeChange.folderToFile(path) }
        }
        return (before, after)
    }
}
