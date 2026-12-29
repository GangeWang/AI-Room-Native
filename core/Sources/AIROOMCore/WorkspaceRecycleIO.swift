#if os(Windows)
import AIROOMFiles
import Foundation

/// The transaction owns the order of operations. The file adapter owns
/// native handles, including their lifetime throughout the supplied closures.
protocol WorkspaceRecycleIO: Sendable {
    typealias Stamp = WindowsRecycleFiles.Stamp
    func entry(at url: URL) throws -> TransactionFiles.Entry?
    func children(of directory: URL) throws -> [URL]
    func withDirectory<T>(_ directory: URL, under root: URL, _ body: (Stamp) throws -> T) throws -> T
    func withOwner<T>(_ url: URL, _ body: (Data) throws -> T) throws -> T
    func withReceipt<T>(_ url: URL, _ body: (Data) throws -> (result: T, consumed: Bool)) throws -> T
    func writeReceipt(_ data: Data, named name: String, in directory: URL, under root: URL, request: UUID) throws -> URL
    func identity(of url: URL) throws -> Stamp
    func checkReaders(_ item: URL) throws
    func size(_ item: URL, matching stamp: Stamp) -> Int64?
    func move(_ item: URL, to target: URL, matching stamp: Stamp) throws
    func removeEmptyDirectory(_ directory: URL, matching stamp: Stamp) throws
    func erase(_ item: URL, matching stamp: Stamp) throws
}

/// Tests can replace individual steps while exercising the real NTFS
/// identity and receipt checks for all other steps.
extension WorkspaceRecycleIO {
    func entry(at url: URL) throws -> TransactionFiles.Entry? { try TransactionFiles().entry(at: url) }
    func children(of directory: URL) throws -> [URL] { try TransactionFiles().children(of: directory) }
    func withDirectory<T>(_ directory: URL, under root: URL, _ body: (Stamp) throws -> T) throws -> T {
        try WindowsRecycleFiles.withDirectory(directory, under: root, body)
    }
    func withOwner<T>(_ url: URL, _ body: (Data) throws -> T) throws -> T {
        try WindowsRecycleFiles.withOwner(url, body)
    }
    func withReceipt<T>(_ url: URL, _ body: (Data) throws -> (result: T, consumed: Bool)) throws -> T {
        try WindowsRecycleFiles.withReceipt(url, body)
    }
    func writeReceipt(_ data: Data, named name: String, in directory: URL, under root: URL, request: UUID) throws -> URL {
        try WindowsRecycleFiles.writeReceipt(data, named: name, in: directory, under: root, request: request)
    }
    func identity(of url: URL) throws -> Stamp { try WindowsRecycleFiles.identity(of: url) }
    func checkReaders(_ item: URL) throws { try WindowsRecycleFiles.checkReaders(item) }
    func size(_ item: URL, matching stamp: Stamp) -> Int64? { WindowsRecycleFiles.size(item, matching: stamp) }
    func move(_ item: URL, to target: URL, matching stamp: Stamp) throws {
        try WindowsRecycleFiles.move(item, to: target, matching: stamp)
    }
    func removeEmptyDirectory(_ directory: URL, matching stamp: Stamp) throws {
        try WindowsRecycleFiles.removeEmptyDirectory(directory, matching: stamp)
    }
    func erase(_ item: URL, matching stamp: Stamp) throws { try WindowsRecycleFiles.erase(item, matching: stamp) }
}

struct NativeWorkspaceRecycleIO: WorkspaceRecycleIO {}
#endif
