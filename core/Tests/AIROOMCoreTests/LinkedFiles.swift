import Foundation
import XCTest

#if os(Windows)
/// A link can appear between two claims. Windows follows links itself, so these are real junctions.
final class LinkedFiles: FileManager, @unchecked Sendable {
    func link(_ path: String, to destination: String?) {
        let link = URL(fileURLWithPath: path), folder = link.deletingLastPathComponent()
        guard let destination else {
            try? removeItem(at: link)
            XCTAssertNoThrow(try createDirectory(at: link, withIntermediateDirectories: true))
            return
        }
        // "/etc" stands for a folder outside the worktree.
        let target = destination.hasPrefix("/") ? folder.deletingLastPathComponent().appendingPathComponent("outside")
            : folder.appendingPathComponent(destination)
        XCTAssertNoThrow(try createDirectory(at: target, withIntermediateDirectories: true))
        try? removeItem(at: link)
        XCTAssertNoThrow(try WindowsFileFixture.junction(at: link, to: target))
    }
}
#else
/// Symlinks that exist only in the test, so a link can appear between two claims.
final class LinkedFiles: FileManager {
    private let lock = NSLock()
    private var links: [String: String] = [:]
    func link(_ path: String, to destination: String?) { lock.lock(); links[path] = destination; lock.unlock() }
    override func destinationOfSymbolicLink(atPath path: String) throws -> String {
        lock.lock(); defer { lock.unlock() }
        guard let destination = links[path] else { throw CocoaError(.fileReadNoSuchFile) }
        return destination
    }
}
#endif
