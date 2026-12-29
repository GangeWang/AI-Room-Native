#if os(Windows)
import AIROOMCore
import AIROOMFiles
@testable import AIROOMWindowsStage
import Foundation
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
