#if os(Windows)
import AIROOMCore
import AIROOMFiles
@testable import AIROOMWindowsStage
import Foundation
import XCTest

final class WindowsPlatformTests: XCTestCase {
    let files = FileManager.default

    func testSteamLibrariesIncludeAnotherDriveAndSpacesButNotRelativeOrNetworkPaths() throws {
        let root = files.temporaryDirectory.appendingPathComponent("airoom-steam-\(UUID())")
        let steam = root.appendingPathComponent("Steam")
        let library = root.appendingPathComponent("遊戲 Library")
        let exe = library.appendingPathComponent("steamapps/common/VTube Studio/VTube Studio.exe")
        let config = steam.appendingPathComponent("steamapps/libraryfolders.vdf")
        try files.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let escaped = library.path.replacingOccurrences(of: "/", with: "\\\\")
        let vdf = #"""
        "libraryfolders"
        {
           "0"  {
               "path"   "\#(escaped)"
           }
           "path"    "\\\\network.invalid\\data"
           "path"    "C:relative"
           "path"    "..\\outside"
           "path"    "C:\\..\\escape"
           "path"    "C:\\AUX"
           "label"   "not a library"
        }
        """#
        try vdf.write(to: config, atomically: true, encoding: .utf8)
        XCTAssertEqual(WindowsVTubeStudio.libraries(vdf).map(\.path), [library.path])
        XCTAssertNil(WindowsVTubeStudio.installation(in: [steam]))
        try files.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("test file, not a program".utf8).write(to: exe)
        XCTAssertEqual(WindowsVTubeStudio.installation(in: [steam])?.path, exe.path)
    }

    func testOnlyTheLocalSyntheticListenerAnswers() throws {
        let listening = try LocalWebSocket(), unavailable = try LocalWebSocket(listening: false)
        XCTAssertTrue(WindowsVTubeStudio.tryListening(listening.port))
        XCTAssertFalse(WindowsVTubeStudio.tryListening(unavailable.port))
        XCTAssertFalse(WindowsVTubeStudio.tryListening(0))
        XCTAssertFalse(WindowsVTubeStudio.tryListening(65536))
        withExtendedLifetime((listening, unavailable)) {}
    }

    func testBackgroundIsAnExactSizedPNGAndKeepsExistingCustomArtwork() throws {
        let folder = files.temporaryDirectory.appendingPathComponent("airoom-obs-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let path = try WindowsBackground.write(width: 1280, height: 720, under: folder)
        let first = URL(fileURLWithPath: path), image = try Data(contentsOf: first)
        XCTAssertEqual(image.prefix(8), Data([137, 80, 78, 71, 13, 10, 26, 10]))
        XCTAssertEqual(Array(image[16..<24]), [0, 0, 5, 0, 0, 0, 2, 208])
        XCTAssertEqual(try WindowsBackground.write(width: 1280, height: 720, under: folder), path)
        try Data("changed artwork".utf8).write(to: first)
        XCTAssertNotEqual(try WindowsBackground.write(width: 1280, height: 720, under: folder), path)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "changed artwork")
        for dimension in [Int.min, -1, 0, 1, 8_193, Int.max] {
            XCTAssertThrowsError(try WindowsBackground.render(width: dimension, height: 720))
        }
        XCTAssertThrowsError(try WindowsBackground.render(width: 8192, height: 8192))
        if let directory = ProcessInfo.processInfo.environment["AIROOM_SAMPLES"] {
            let asset = URL(fileURLWithPath: directory).appendingPathComponent("obs-background.png")
            try image.write(to: asset, options: .atomic)
        }
    }
}
#endif
