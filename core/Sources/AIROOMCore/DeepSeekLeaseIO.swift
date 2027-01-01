#if os(Windows)
import AIROOMFiles
import Foundation

/// Everything the leases ask of the disk beyond what the workspace bin does, so
/// that a test can let a single call fail.
protocol DeepSeekLeaseIO: WorkspaceRecycleIO {
    func lease(_ file: URL) throws -> WindowsFileLease
    func look(at lease: URL, limit: Int) throws -> WindowsFileLease.Look
    func names(in directory: URL, startingWith prefix: String) throws -> [String]
    func makeDirectory(_ directory: URL) throws -> WindowsNewDirectory
    func place(_ folder: WindowsNewDirectory, at slot: URL) throws
    /// Does not begin while somebody reads any of it. A file that somebody opens
    /// after that stays too, with all that was not reached yet.
    func eraseUnread(_ item: URL, matching stamp: Stamp) throws
}

extension DeepSeekLeaseIO {
    func lease(_ file: URL) throws -> WindowsFileLease { try WindowsFileLease(file) }
    func look(at lease: URL, limit: Int) throws -> WindowsFileLease.Look { try WindowsFileLease.look(lease, limit: limit) }
    func names(in directory: URL, startingWith prefix: String) throws -> [String] {
        try TransactionFiles().names(in: directory, startingWith: prefix)
    }
    func makeDirectory(_ directory: URL) throws -> WindowsNewDirectory { try WindowsNewDirectory(directory) }
    func place(_ folder: WindowsNewDirectory, at slot: URL) throws { try folder.move(to: slot) }
    func eraseUnread(_ item: URL, matching stamp: Stamp) throws {
        try WindowsRecycleFiles.erase(item, matching: stamp, unread: true)
    }
}

struct NativeDeepSeekLeaseIO: DeepSeekLeaseIO {}
#endif
