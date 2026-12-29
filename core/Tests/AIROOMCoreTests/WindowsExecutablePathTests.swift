#if os(Windows)
import AIROOMFiles
import AIROOMProcesses
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// Copy Windows' own tar for a local, non-interactive --version probe.
/// No model installation, shell or account is involved.
final class WindowsExecutablePathTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "image-\(Foundation.UUID())", isDirectory: true)
    private var program: URL {
        let windows = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:/Windows"
        return URL(fileURLWithPath: windows, isDirectory: true).appendingPathComponent("System32/tar.exe")
    }

    override func setUpWithError() throws { try TransactionFiles().createPrivateDirectory(root) }
    override func tearDownWithError() throws { try WorkspaceCopies().remove(root) }

    private func folder(units: Int) throws -> URL {
        let width = units - root.path.utf16.count - 1
        let prefix = "選單 🍵\(Foundation.UUID().uuidString.prefix(10))"
        guard width >= prefix.utf16.count, width <= 255 else { throw CocoaError(.fileWriteInvalidFileName) }
        let name = prefix + String(repeating: "q", count: width - prefix.utf16.count)
        try WindowsFileFixture.makeFolder(named: name, in: root)
        let folder = root.appendingPathComponent(name, isDirectory: true)
        XCTAssertEqual(folder.path.utf16.count, units)
        return folder
    }

    private func install(units: Int) throws -> URL {
        let directory = try folder(units: units - "/dsh.exe".utf16.count)
        let file = directory.appendingPathComponent("dsh.exe", isDirectory: false)
        XCTAssertEqual(file.path.utf16.count, units)
        let destination = try XCTUnwrap(WindowsLandingPath.extended(file))
        let copied = PathRules.windows.native(program.path).withCString(encodedAs: UTF16.self) { source in
            destination.withCString(encodedAs: UTF16.self) { CopyFileW(source, $0, true) }
        }
        guard copied else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        return file
    }

    func testExplicitPathSearchVersionAndCompanionAtExecutableBoundary() throws {
        for length in [259, 260, 300] {
            let file = try install(units: length)
            let parent = file.deletingLastPathComponent()
            let path = PathRules.windows.native(file.path)
            let specified = try CommandPlan.resolveExecutable(agent: .deepseek, settings: NativeSettings(deepseekPath: path),
                                                              environment: [:], home: root.path)
            XCTAssertEqual(specified.path, file.path)
            let found = try CommandPlan.resolveExecutable(agent: .deepseek, settings: NativeSettings(),
                environment: ["Path": PathRules.windows.native(parent.path)], home: root.path)
            XCTAssertEqual(found.path, file.path)
            let host = parent.appendingPathComponent("host.exe", isDirectory: false)
            XCTAssertEqual(ExecutableDiscovery.companion(named: "dsh", beside: host)?.path, file.path)
            XCTAssertNil(ExecutableDiscovery.companion(named: "absent", beside: host))
            XCTAssertEqual(ExecutableDiscovery.firstNode([file.path], acceptable: { $0 == file }), file)
            XCTAssertTrue(try XCTUnwrap(ExecutableDiscovery.installedNodeVersion(specified)).lowercased().contains("tar"))
        }
    }

    func testChildStartsAtTheExecutableBoundaryWhileCwdStaysShort() throws {
        for length in [259, 260, 300] {
            let file = try install(units: length)
            let child = ChildProcess(executable: file, arguments: ["--version"], directory: root)
            var output = Data()
            XCTAssertEqual(try child.runReadingOutput(timeout: 10) { output.append($0) }, 0)
            XCTAssertTrue(String(decoding: output, as: UTF8.self).lowercased().contains("tar"))
        }
    }

    func testLongTempDoesNotExtendOrRelaxTheWorkingDirectoryLimit() throws {
        for length in [258, 259, 260, 300] {
            let directory = try folder(units: length)
            let temporary = PathRules.windows.native(directory.path)
            let version = ChildProcess(executable: program, arguments: ["--version"], directory: root,
                                       environment: ["TEMP": temporary, "TMP": temporary])
            XCTAssertEqual(try version.runReadingOutput(timeout: 10) { _ in }, 0)
            let cwd = ChildProcess(executable: program, arguments: ["--version"], directory: directory)
            if length == 258 {
                XCTAssertEqual(try cwd.runReadingOutput(timeout: 10) { _ in }, 0)
            } else {
                XCTAssertThrowsError(try cwd.run()) { error in
                    XCTAssertEqual((error as? WindowsWorkingDirectoryLimit)?.excess, length - 258)
                }
                XCTAssertFalse(cwd.isRunning)
            }
        }
    }

    func testDeepDirectoriesAndScriptWrappersCannotShadowABinary() throws {
        let parent = try folder(units: 280)
        try WindowsFileFixture.makeFolder(named: "dsh.exe", in: parent)
        let impostor = parent.appendingPathComponent("dsh.exe", isDirectory: false)
        XCTAssertFalse(ExecutableDiscovery.isExecutable(impostor))
        let real = try install(units: 300)
        XCTAssertEqual(try ExecutableDiscovery.firstExecutable([impostor.path, real.path])?.path, real.path)
        let script = parent.appendingPathComponent("dsh.cmd", isDirectory: false)
        let child = ChildProcess(executable: script, arguments: [])
        XCTAssertThrowsError(try child.run())
        XCTAssertFalse(child.isRunning)
    }
}
#endif
