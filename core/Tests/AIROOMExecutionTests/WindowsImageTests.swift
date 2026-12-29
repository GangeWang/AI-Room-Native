#if os(Windows)
import Foundation
import WinSDK
import XCTest
@testable import AIROOMProcesses

final class WindowsImageTests: XCTestCase {
    func testImageUsesWideUnitsRetriesTruncationAndPreservesTheWholeHostName() throws {
        // Simulate the Windows result for the problematic UTF-8 lengths, plus
        // names that actually exceed one or two UTF-16 buffers.
        for length in [259, 260, 261, 262, 263, 264, 270, 283, 520, 900] {
            let head = "C:\\套件🍵\\"
            let tail = "\\airoom-host.exe"
            let width = length - head.utf8.count - tail.utf8.count
            let middle = String(repeating: "a\\", count: (width - 1) / 2) + (width.isMultiple(of: 2) ? "bb" : "b")
            let native = head + middle + tail
            XCTAssertEqual(native.utf8.count, length)
            let spelling = Array(native.utf16)
            var requests: [Int] = []
            let image = WindowsExecutable.image { output, capacity in
                requests.append(Int(capacity))
                let size = min(Int(capacity), spelling.count)
                for i in 0..<size { output[i] = spelling[i] }
                return DWORD(size)
            }
            XCTAssertEqual(try XCTUnwrap(image).path, native.replacingOccurrences(of: "\\", with: "/"))
            XCTAssertEqual(requests.first, 260)
            XCTAssertTrue(try XCTUnwrap(requests.last) > spelling.count)
        }
        let running = try XCTUnwrap(WindowsExecutable.image())
        XCTAssertEqual(running.pathExtension.lowercased(), "exe")
        let ownName = running.deletingPathExtension().lastPathComponent
        XCTAssertEqual(ExecutableDiscovery.companion(named: ownName)?.path, running.path)
    }

    func testModuleNameFailsClosedOnErrorsAndBoundsRepeatedTruncation() {
        XCTAssertNil(WindowsExecutable.image { _, _ in 0 })
        var calls = 0
        XCTAssertNil(WindowsExecutable.image { _, length in
            calls += 1
            return calls > 10 ? 0 : length
        })
        XCTAssertEqual(calls, 8)
        for invalid: WCHAR in [0, 0xD800] {
            XCTAssertNil(WindowsExecutable.image { output, _ in
                let units = Array("C:\\a".utf16) + [invalid] + Array(".exe".utf16)
                for (index, unit) in units.enumerated() { output[index] = unit }
                return DWORD(units.count)
            })
        }
    }

    func testOnlyOrdinaryPathsGainAnExtendedApplicationName() throws {
        let root = "C:\\工具\\"
        let pad = String(repeating: "x", count: 125) + "\\"
        let exe = pad + pad + "dsh.exe"
        XCTAssertEqual(WindowsExecutable.applicationName(root + "short.exe"), root + "short.exe")
        XCTAssertEqual(WindowsExecutable.applicationName(root + exe), "\\\\?\\" + root + exe)
        XCTAssertEqual(WindowsExecutable.applicationName("\\\\server\\share\\" + exe), "\\\\?\\UNC\\server\\share\\" + exe)
        for base in ["\\\\?\\C:\\", "\\\\.\\", "C:", "", "C:\\..\\", "C:\\alias.\\", "C:\\alias \\", "C:\\x:y\\", "C:\\x\0y\\"] {
            XCTAssertNil(WindowsExecutable.applicationName(base + exe), base)
        }
    }
}
#endif
