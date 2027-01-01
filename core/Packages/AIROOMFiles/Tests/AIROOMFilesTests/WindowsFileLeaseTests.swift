#if os(Windows)
import Foundation
import WinSDK
import XCTest
@testable import AIROOMFiles

/// The lock and its record on real files. That a killed process lets go is
/// tested with the DeepSeek copies, which are what it is for.
final class WindowsFileLeaseTests: XCTestCase {
    private let files = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("lease-\(UUID())", isDirectory: true)
    private var file: URL { root.appendingPathComponent("租約 🍵.json") }

    override func setUpWithError() throws { try files.createPrivateDirectory(root) }
    override func tearDownWithError() throws { try files.removeDirectory(root) }

    private func expect(_ failure: WindowsRecycleFiles.Failure, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual(WindowsRecycleFiles.failure($0), failure, "\($0)", line: line) }
    }

    private func open(sharing share: Int32) throws -> HANDLE {
        let handle = file.path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(share), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        return handle
    }

    func testOnlyOneTakerHasItAndLetsGoByClosing() throws {
        XCTAssertEqual(try WindowsFileLease.look(file, limit: 9), .none)
        XCTAssertNil(try files.entry(at: file))
        let first = try WindowsFileLease(file)
        expect(.busy) { _ = try WindowsFileLease(self.file) }
        XCTAssertThrowsError(try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("moved")))
        XCTAssertThrowsError(try files.unlinkIfPresent(file))
        XCTAssertEqual(try files.children(of: root).map(\.lastPathComponent), [file.lastPathComponent])
        first.close()
        var second: WindowsFileLease? = try WindowsFileLease(file)
        XCTAssertNotNil(second)
        expect(.busy) { _ = try WindowsFileLease(self.file) }
        second = nil
        try WindowsFileLease(file).remove()
        XCTAssertNil(try files.entry(at: file))
    }

    func testTheRecordIsReplacedAsAWholeAndALongerFileIsNoticed() throws {
        let lease = try WindowsFileLease(file)
        XCTAssertEqual(try lease.read(limit: 4), Data())
        try lease.write(Data("a long record".utf8))
        try lease.write(Data("short".utf8))
        XCTAssertEqual(try lease.read(limit: 5), Data("short".utf8))
        XCTAssertEqual(try lease.read(limit: 3), Data("shor".utf8))
        lease.close()
        XCTAssertEqual(try files.read(file), Data("short".utf8))
        XCTAssertThrowsError(try lease.write(Data([1])))
        XCTAssertThrowsError(try lease.read(limit: 1))
        XCTAssertEqual(try WindowsFileLease(file).read(limit: 9), Data("short".utf8))
    }

    func testLookingSeesTheRecordAndTheOwnerButStandsInNobodysWay() throws {
        let lease = try WindowsFileLease(file)
        try lease.write(Data("mine".utf8))
        XCTAssertEqual(try WindowsFileLease.look(file, limit: 9), .held)
        lease.close()
        XCTAssertEqual(try WindowsFileLease.look(file, limit: 2), .free(Data("min".utf8)))
        // An indexer that shares everything prevents neither taking nor removing it.
        let reader = try open(sharing: FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
        defer { CloseHandle(reader) }
        XCTAssertEqual(try WindowsFileLease.look(file, limit: 9), .free(Data("mine".utf8)))
        try WindowsFileLease(file).remove()
        XCTAssertNil(try files.entry(at: file))
        let next = try WindowsFileLease(file)
        XCTAssertEqual(try next.read(limit: 9), Data())
        next.close()
        // Somebody who shares nothing is not an owner. That is a failure to look.
        let foreign = try open(sharing: 0)
        defer { CloseHandle(foreign) }
        expect(.busy) { _ = try WindowsFileLease.look(self.file, limit: 9) }
    }

    func testAReadOnlyFileIsStillOwnedByOneAndCanBeRemovedButNotRewritten() throws {
        try files.writeNew(Data("mine".utf8), to: file)
        XCTAssertTrue(file.path.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_READONLY)) })
        let lease = try WindowsFileLease(file)
        expect(.busy) { _ = try WindowsFileLease(self.file) }
        XCTAssertEqual(try WindowsFileLease.look(file, limit: 9), .held)
        XCTAssertThrowsError(try lease.write(Data("other".utf8)))
        XCTAssertEqual(try lease.read(limit: 9), Data("mine".utf8))
        try lease.remove()
        XCTAssertNil(try files.entry(at: file))
    }

    func testAFolderAndASecondNameAreRefusedAndStayUnchanged() throws {
        try files.createPrivateDirectory(file)
        XCTAssertThrowsError(try WindowsFileLease(file))
        XCTAssertThrowsError(try WindowsFileLease.look(file, limit: 9))
        XCTAssertEqual(try files.entry(at: file)?.kind, .directory)
        try files.removeEmptyDirectory(file)
        let original = root.appendingPathComponent("original")
        try files.writeNew(Data("theirs".utf8), to: original)
        try files.linkExclusive(from: original, to: file)
        expect(.unsafe) { _ = try WindowsFileLease(self.file) }
        expect(.unsafe) { _ = try WindowsFileLease.look(self.file, limit: 9) }
        XCTAssertEqual(try files.read(original), Data("theirs".utf8))
    }

    func testAPrefixFindsExactlyTheNamesThatStartWithIt() throws {
        XCTAssertThrowsError(try files.names(in: root.appendingPathComponent("missing"), startingWith: "ad"))
        XCTAssertEqual(try files.names(in: root, startingWith: "ad"), [])
        let wanted = [".airoom-dsh-lease-a.json", ".airoom-dsh-lease-茶🍵.json", ".airoom-dsh-lease-"]
        // A long name's short form may begin with the same letters, as in AIROOM~1.
        let others = [".airoom-dsh-aside-a", "airoom-dsh-lease-a.json", ".AIROOM-DSH-LEASE-b", "x.airoom-dsh-lease-a", "a long name.airoom-dsh-lease"]
        for name in wanted + others { try files.createPrivateDirectory(root.appendingPathComponent(name)) }
        XCTAssertEqual(try files.names(in: root, startingWith: ".airoom-dsh-lease-").sorted(), wanted.sorted())
        try files.createPrivateDirectory(root.appendingPathComponent("a dsh name that needs a short one"))
        XCTAssertEqual(try files.names(in: root, startingWith: "ADSHNA"), [])
    }
}
#endif
