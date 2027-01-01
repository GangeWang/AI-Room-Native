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

    #if os(Windows)
    // NTFS can distinguish two spellings that Swift treats as one key, even
    // when each snapshot contains just one of them. Check before merging.
    static func requireMatchingSpellings(_ before: Files, _ after: Files) throws {
        for path in after.keys {
            if let i = before.index(forKey: path), !before[i].key.utf8.elementsEqual(path.utf8) {
                throw WorkspaceError.unsafeFile(path)
            }
        }
    }
    #endif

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
                     destination: @autoclosure () throws -> WorkspaceDirectory,
                     writing: Bool = true, delivered: [String] = [],
                     entries: TransactionFiles = TransactionFiles()) throws -> (Files, Files) {
        // Reopening or inspecting an interrupted round must remain possible.
        guard writing else { return try (staging.inventory(baseline), staging.inventory(work)) }
        var oldFolders = Folders(baseline), newFolders = Folders(work)
        let before = try staging.inventory(baseline, onFolder: { oldFolders.insert($0) })
        let after = try staging.inventory(work, onFolder: { newFolders.insert($0) })
        for path in Set(before.keys).union(delivered).sorted() where after[path] == nil {
            if try newFolders.contains(path, using: entries) { throw WorkspaceTypeChange.fileToFolder(path) }
        }
        for path in after.keys.sorted() where before[path] == nil {
            guard try oldFolders.contains(path, using: entries) else { continue }
            // A previous deletion can leave an empty directory in the baseline.
            // Count even ignored children. Only a confirmed absence at the
            // destination permits an ordinary addition, never a replacement.
            let folder = baseline.appendingPathComponent(path, isDirectory: true)
            guard (try? entries.children(of: folder).isEmpty) == true,
                  (try? destination().holds(nil, at: path)) == true else {
                throw WorkspaceTypeChange.folderToFile(path)
            }
        }
        return (before, after)
    }
}
