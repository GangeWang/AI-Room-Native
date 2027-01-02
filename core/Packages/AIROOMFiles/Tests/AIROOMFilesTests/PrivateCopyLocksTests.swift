#if os(macOS)
import Darwin
import Foundation
import XCTest
@testable import AIROOMFiles

final class PrivateCopyLocksTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("locks-\(UUID())", isDirectory: true)
    private var owner: URL { root.appendingPathComponent("members/owner.txt") }
    private var storage: URL { root.appendingPathComponent("copies/stage", isDirectory: true) }

    override func setUpWithError() throws {
        try fm.createDirectory(at: storage, withIntermediateDirectories: true)
        try fm.createDirectory(at: owner.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([7]).write(to: owner)
    }

    override func tearDownWithError() throws {
        try fm.setAttributes([.immutable: false], ofItemAtPath: owner.path)
        let entries = try XCTUnwrap(fm.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let file as URL in entries {
            var info = stat()
            if lstat(file.path, &info) == 0, info.st_flags & UInt32(UF_IMMUTABLE) != 0 {
                try fm.setAttributes([.immutable: false], ofItemAtPath: file.path)
            }
        }
        try fm.removeItem(at: root)
    }

    private func flags(_ file: URL) throws -> UInt32 {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        return info.st_flags
    }

    func testOnlyPrivateDestinationsLoseTheFinderLockAndKeepOtherFlags() throws {
        let mask = UInt32(UF_IMMUTABLE | UF_HIDDEN)
        XCTAssertEqual(chflags(owner.path, mask), 0)
        let sourceFlags = try flags(owner)
        XCTAssertEqual(sourceFlags & mask, mask)
        let managed = try WorkspaceCopies().managingPrivateCopies(under: root, containers: ["copies"])
        let privateFile = storage.appendingPathComponent("private")
        try managed.copy(owner, to: privateFile)
        XCTAssertEqual(try flags(privateFile), sourceFlags & ~UInt32(UF_IMMUTABLE))
        let home = owner.deletingLastPathComponent().appendingPathComponent("other")
        try managed.copy(owner, to: home)
        let unmanaged = storage.appendingPathComponent("not-managed")
        try WorkspaceCopies().copy(owner, to: unmanaged)
        for file in [home, unmanaged, owner] {
            XCTAssertEqual(try flags(file), sourceFlags)
            XCTAssertEqual(try Data(contentsOf: file), Data([7]))
        }
    }

    func testPhysicalSpellingOfPrivateDirectoryRetiresOldLockedFiles() throws {
        // Directory listings can return /private/var when storage was opened
        // through /var. Use a fixture alias so the test works on every host.
        let real = root.appendingPathComponent("actual", isDirectory: true)
        let link = root.appendingPathComponent("alias", isDirectory: true)
        let stage = real.appendingPathComponent("desk/copies/discarded/old", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let alias = link.appendingPathComponent("desk", isDirectory: true)
        let copy = stage.appendingPathComponent("old")
        try fm.copyItem(at: owner, to: copy)
        try fm.setAttributes([.immutable: true], ofItemAtPath: copy.path)
        let managed = try WorkspaceCopies().managingPrivateCopies(under: alias, containers: ["copies"])
        let listed = try XCTUnwrap(managed.children(of: stage.deletingLastPathComponent()).first)
        try managed.remove(listed)
        XCTAssertFalse(fm.fileExists(atPath: stage.path))
        XCTAssertEqual(try Data(contentsOf: owner), Data([7]))
    }

    func testReplacedRootDoesNotClearTheOldOrTheNewOccupantsLock() throws {
        let desk = root.appendingPathComponent("desk", isDirectory: true)
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        let copy = desk.appendingPathComponent("copies/old")
        func create() throws {
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: owner, to: copy)
            try fm.setAttributes([.immutable: true], ofItemAtPath: copy.path)
        }
        try create()
        let locks = try PrivateCopyLocks(under: desk, containers: ["copies"])
        try fm.moveItem(at: desk, to: moved)
        try create()
        XCTAssertThrowsError(try locks.clear(in: copy))
        XCTAssertNotEqual(try flags(copy) & UInt32(UF_IMMUTABLE), 0)
        XCTAssertNotEqual(try flags(moved.appendingPathComponent("copies/old")) & UInt32(UF_IMMUTABLE), 0)
    }

    func testLegacyCleanupDoesNotUnlockAnOwnersHardLink() throws {
        let link = storage.appendingPathComponent("also-owner")
        try fm.linkItem(at: owner, to: link)
        try fm.setAttributes([.immutable: true], ofItemAtPath: owner.path)
        let managed = try WorkspaceCopies().managingPrivateCopies(under: root, containers: ["copies"])
        XCTAssertThrowsError(try managed.remove(storage))
        XCTAssertNotEqual(try flags(owner) & UInt32(UF_IMMUTABLE), 0)
        XCTAssertEqual(try Data(contentsOf: owner), Data([7]))
    }

    func testNeitherInnerLinkNorLinkedAncestorLeadsToThePersonalFolder() throws {
        let link = storage.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: owner.deletingLastPathComponent())
        try fm.setAttributes([.immutable: true], ofItemAtPath: owner.path)
        let locks = try PrivateCopyLocks(under: root, containers: ["copies"])
        XCTAssertFalse(try locks.clear(in: storage))
        XCTAssertFalse(try locks.clear(in: link))
        XCTAssertThrowsError(try locks.clear(in: link.appendingPathComponent("owner.txt")))
        XCTAssertFalse(try locks.clear(in: owner))
        XCTAssertFalse(try locks.clear(in: storage.appendingPathComponent("../../members/owner.txt")))
        XCTAssertNotEqual(try flags(owner) & UInt32(UF_IMMUTABLE), 0)
    }

    func testAHiddenLockedFolderAndItsContentsAreRemovableWithoutChangingTheSource() throws {
        let source = owner.deletingLastPathComponent()
        try fm.setAttributes([.immutable: true], ofItemAtPath: owner.path)
        try fm.setAttributes([.immutable: true], ofItemAtPath: source.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: source.path) }
        let managed = try WorkspaceCopies().managingPrivateCopies(under: root, containers: ["copies"])
        let target = storage.appendingPathComponent(".folder", isDirectory: true)
        try managed.copy(source, to: target)
        XCTAssertEqual(try flags(target) & UInt32(UF_IMMUTABLE), 0)
        XCTAssertEqual(try flags(target.appendingPathComponent("owner.txt")) & UInt32(UF_IMMUTABLE), 0)
        try managed.remove(target)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertNotEqual(try flags(owner) & UInt32(UF_IMMUTABLE), 0)
        XCTAssertNotEqual(try flags(source) & UInt32(UF_IMMUTABLE), 0)
    }
}
#endif
