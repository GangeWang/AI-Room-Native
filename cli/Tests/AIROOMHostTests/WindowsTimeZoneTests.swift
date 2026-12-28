#if os(Windows)
@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import WinSDK
import XCTest

final class WindowsTimeZoneTests: XCTestCase {
    /// Whatever language this Windows speaks, the zone found is as far from GMT as Windows says.
    func testTheZoneAgreesWithWindows() throws {
        let zone = try XCTUnwrap(WindowsTimeZone.current)
        var utc = SYSTEMTIME(), local = SYSTEMTIME(), a = FILETIME(), b = FILETIME()
        GetSystemTime(&utc)
        XCTAssertTrue(SystemTimeToTzSpecificLocalTime(nil, &utc, &local))
        XCTAssertTrue(SystemTimeToFileTime(&utc, &a) && SystemTimeToFileTime(&local, &b))
        func ticks(_ time: FILETIME) -> Int64 { Int64(time.dwHighDateTime) << 32 | Int64(time.dwLowDateTime) }
        XCTAssertEqual(zone.secondsFromGMT(), Int((ticks(b) - ticks(a)) / 10_000_000))
    }

    /// Setting the default can trap inside Foundation even for valid TimeZone
    /// objects. Exercise every Windows key in a child so a failure names the key.
    func testEachWindowsTimeZoneCanBecomeTheDefault() throws {
        let variable = "AIROOM_TEST_WINDOWS_ZONE_INDEX"
        var info = DYNAMIC_TIME_ZONE_INFORMATION()
        if let value = ProcessInfo.processInfo.environment[variable] {
            let index = try XCTUnwrap(DWORD(value))
            XCTAssertEqual(EnumDynamicTimeZoneInformation(index, &info), DWORD(ERROR_SUCCESS))
            let reading = try XCTUnwrap(WindowsTimeZone(info, period: DWORD(TIME_ZONE_ID_STANDARD)))
            let now = Date.now
            reading.adopt(at: now)
            XCTAssertEqual(Calendar.current.timeZone.secondsFromGMT(for: now), reading.secondsFromGMT)
            print("adopted Windows zone \(index)")
            return
        }

        let runner = URL(fileURLWithPath: CommandLine.arguments[0])
        let selector = "AIROOMHostTests.WindowsTimeZoneTests/testEachWindowsTimeZoneCanBecomeTheDefault"
        var environment = ProcessInfo.processInfo.environment.filter {
            ["PATH", "SYSTEMROOT", "TMP", "TEMP"].contains($0.key.uppercased())
        }
        var index: DWORD = 0
        while true {
            let status = EnumDynamicTimeZoneInformation(index, &info)
            if status == DWORD(ERROR_NO_MORE_ITEMS) { break }
            guard status == DWORD(ERROR_SUCCESS) else { return XCTFail("Cannot enumerate time zones: \(status)") }
            let reading = try XCTUnwrap(WindowsTimeZone(info, period: DWORD(TIME_ZONE_ID_STANDARD)))
            environment[variable] = String(index)
            let child = ChildProcess(executable: runner, arguments: [selector], environment: environment)
            var output = Data()
            let exit = try child.runReadingOutput(timeout: 15) { output.append($0) }
            XCTAssertEqual(exit, 0, "Could not adopt \(reading.key)")
            XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("adopted Windows zone \(index)"),
                          "The time zone check did not complete for \(reading.key)")
            index += 1
        }
        XCTAssertGreaterThan(index, 0)
    }

    func testMissingOrStaleRulesUseTheOffsetReportedByWindows() throws {
        let winter = Date(timeIntervalSince1970: 1_800_014_400)
        for (key, offset) in [("UTC", 0), ("Not a Windows zone", 20_700), ("Taipei Standard Time", 25_200)] {
            let reading = WindowsTimeZone(key: key, secondsFromGMT: offset)
            XCTAssertEqual(reading.zone(at: winter)?.secondsFromGMT(for: winter), offset)
        }
        let pacific = WindowsTimeZone(key: "Pacific Standard Time", secondsFromGMT: -28_800)
        let summer = Date(timeIntervalSince1970: 1_815_652_800)
        XCTAssertEqual(pacific.zone(at: winter)?.secondsFromGMT(for: summer), -25_200)
        let fixed = WindowsTimeZone(key: pacific.key, secondsFromGMT: -28_800, daylightDisabled: true)
        XCTAssertEqual(fixed.zone(at: winter)?.secondsFromGMT(for: summer), -28_800)
    }

    func testClockUsesWindowsBiasAndRejectsAnInvalidReading() {
        var info = DYNAMIC_TIME_ZONE_INFORMATION()
        info.Bias = 480
        info.DaylightBias = -60
        XCTAssertNil(WindowsTimeZone(info, period: DWORD.max))
        XCTAssertEqual(WindowsTimeZone(info, period: DWORD(TIME_ZONE_ID_DAYLIGHT))?.secondsFromGMT, -25_200)
        info.DynamicDaylightTimeDisabled = 1
        XCTAssertEqual(WindowsTimeZone(info, period: DWORD(TIME_ZONE_ID_DAYLIGHT))?.secondsFromGMT, -28_800)
    }

    func testKeysOfWindowsBecomeNamesFoundationKnows() {
        XCTAssertEqual(WindowsTimeZone.identifier(of: Array("Taipei Standard Time".utf16)), "Asia/Taipei")
        XCTAssertNil(WindowsTimeZone.identifier(of: Array("台北標準時間".utf16)))
        XCTAssertNil(WindowsTimeZone.identifier(of: []))
    }
}
#endif
