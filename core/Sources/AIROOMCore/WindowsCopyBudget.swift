#if os(Windows)
import AIROOMFiles
import AIROOMProcesses
import Foundation

/// An external tool inherits a normal working directory. The extended paths
/// used by our own file APIs cannot help tools that use traditional Win32 paths.
package struct WindowsCopyBudget: LocalizedError, Equatable {
    let file: String
    let excess: Int
    package var errorDescription: String? { FailureNote.copyPathTooLong.text(String(excess), file) }

    /// For an existing copy, only the actual child directory matters here.
    /// Never re-scan old files as a condition of opening or undoing a round.
    static func check(directory: URL) throws {
        if let limit = WindowsWorkingDirectoryLimit(directory) { throw Self(file: limit.path, excess: limit.excess) }
    }

    static func check(stage: URL, paths: some Sequence<String>) throws {
        let work = stage.appendingPathComponent("work", isDirectory: true)
        let prefix = PathRules.windows.native(work.path)
        var worst = Self(file: prefix, excess: prefix.utf16.count - WindowsWorkingDirectoryLimit.maximum)
        for path in paths.sorted() {
            let name = PathRules.windows.native(work.appendingPathComponent(path).path)
            // A regular file needs one final code unit for the terminating NUL.
            // Its deepest containing directory is at least two units shorter.
            let excess = name.utf16.count - 259
            if excess > worst.excess { worst = Self(file: path, excess: excess) }
        }
        if worst.excess > 0 { throw worst }
    }
}
#endif
