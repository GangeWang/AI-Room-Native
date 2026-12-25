#if os(Windows)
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

    func testKeysOfWindowsBecomeNamesFoundationKnows() {
        XCTAssertEqual(WindowsTimeZone.identifier(of: Array("Taipei Standard Time".utf16)), "Asia/Taipei")
        XCTAssertNil(WindowsTimeZone.identifier(of: Array("台北標準時間".utf16)))
        XCTAssertNil(WindowsTimeZone.identifier(of: []))
    }
}
#endif
