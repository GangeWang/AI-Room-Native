#if os(Windows)
import AIROOMCore
import AIROOMFiles
@testable import AIROOMWindowsStage
import Foundation
import WinSDK
import XCTest

final class WindowsVTubeStudioPathTests: XCTestCase {
    func testOnlyTheLongExecutableGetsTheExtendedPrefix() throws {
        // The emoji occupies two UTF-16 units. No Steam or real executable is needed.
        let library = "C:/遊戲 🎮/" + String(repeating: "a", count: 110) + "/"
        let suffix = "/steamapps/common/VTube Studio/VTube Studio.exe"
        for length in [259, 260, 275, 300] {
            let padding = String(repeating: "b", count: length - library.utf16.count - suffix.utf16.count)
            let app = URL(fileURLWithPath: library + padding + suffix, isDirectory: false)
            XCTAssertEqual(app.path.utf16.count, length)
            let paths = try WindowsVTubeStudio.launchPaths(for: app)
            let plain = PathRules.windows.native(app.path)
            XCTAssertEqual(paths.executable, length < 260 ? plain : #"\\?\"# + plain)
            XCTAssertEqual(paths.directory, PathRules.windows.native(app.deletingLastPathComponent().path))
        }
    }

    func testLauncherStartsTheLongExecutableAndReportsAnOverlongWorkingDirectory() throws {
        // No Steam discovery, network or real VTS. With no arguments the system's
        // where.exe exits immediately. Use the directory returned by Windows, not PATH.
        var system = [WCHAR](repeating: 0, count: 32_768)
        let end = Int(GetSystemDirectoryW(&system, UINT(system.count)))
        guard end > 0 && end < system.count else { return XCTFail("Missing Windows system directory") }
        let tool = URL(fileURLWithPath: String(decoding: system.prefix(end), as: UTF16.self), isDirectory: true)
            .appendingPathComponent("where.exe")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vts-\(UUID())", isDirectory: true)
        try TransactionFiles().createPrivateDirectory(root)
        defer { XCTAssertNoThrow(try removeAfterExit(root)) }

        let launcher = WindowsVTubeStudio.launcher()
        let suffix = "steamapps/common/VTube Studio/VTube Studio.exe"
        for length in [259, 260, 275, 276] {
            let count = length - root.path.utf16.count - suffix.utf16.count - 2
            guard (1...255).contains(count) else { return XCTFail("Need a short temporary root") }
            let library = root.appendingPathComponent(String(repeating: "a", count: count), isDirectory: true)
            let app = library.appendingPathComponent(suffix, isDirectory: false)
            XCTAssertEqual(app.path.utf16.count, length)
            try WorkspaceCopies().create(app.deletingLastPathComponent())
            try WorkspaceCopies().copy(tool, to: app)
            let found = try XCTUnwrap(WindowsVTubeStudio.installation(in: [library]))
            guard found.path == app.path else { return XCTFail("Unexpected VTS location") }
            if length == 276 {
                XCTAssertThrowsError(try launcher.launch(found)) { error in
                    XCTAssertEqual(error as? VTubeStudioLauncher.Failure,
                                   .launchFailed("Win32 267 · …\\VTube Studio\\ · UTF-16 259 > 258"))
                }
            } else {
                XCTAssertNoThrow(try launcher.launch(found), "exe length \(length)")
            }
        }
    }

    // The launcher deliberately leaves the process running. Windows may still
    // be holding the image or its working directory when launch returns.
    private func removeAfterExit(_ root: URL) throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while true {
            do { try WorkspaceCopies().remove(root); return }
            catch {
                guard ContinuousClock.now < deadline else { throw error }
                Sleep(20)
            }
        }
    }

    func testOnlyAnInvalidLongWorkingDirectoryGetsTheLengthHint() {
        let limit = "C:/🎮" + String(repeating: "a", count: 240) + "/VTube Studio"
        XCTAssertEqual(limit.utf16.count, 258)
        let longer = limit.replacingOccurrences(of: "🎮", with: "🎮一")
        XCTAssertEqual(WindowsVTubeStudio.launchFailure(267, directory: limit), .launchFailed("Win32 267"))
        XCTAssertEqual(WindowsVTubeStudio.launchFailure(5, directory: longer), .launchFailed("Win32 5"))
        XCTAssertEqual(WindowsVTubeStudio.launchFailure(267, directory: longer),
                       .launchFailed("Win32 267 · …\\VTube Studio\\ · UTF-16 259 > 258"))
    }
}
#endif
