@testable import AIROOMCore
import AIROOMWording
import Foundation
import XCTest

/// The line both settings pages and the Mac's menu show after a look for updates.
final class UpdateWordsTests: XCTestCase {
    /// 2026-12-31 08:00:00 GMT
    private let now = Date(timeIntervalSince1970: 1_798_704_000)

    private func words(_ phase: UpdateReminders.Status.Phase, _ language: InterfaceLanguage, at time: Date? = nil) -> String {
        UpdateReminders.Status(phase: phase, language: language).text(at: time ?? now)
    }

    func testEachFailureHasItsOwnWords() {
        XCTAssertEqual(words(.limited(until: nil), .zhTW), "GitHub 暫時限制這個網路的查詢次數，請稍後再試。")
        XCTAssertEqual(words(.limited(until: nil), .english), "GitHub is limiting requests from this network. Try again later.")
        XCTAssertEqual(words(.unusable, .zhTW), "GitHub 沒有回傳可用的版本資訊，請稍後再試。")
        XCTAssertEqual(words(.unusable, .english), "GitHub returned no usable release information. Try again later.")
        XCTAssertEqual(words(.unreachable, .zhTW), "無法連到 GitHub，請稍後再試。")
        XCTAssertEqual(words(.unreachable, .english), "Couldn't reach GitHub. Try again later.")
    }

    /// The owner's time zone and the computer's own clock format, as everywhere else in the app.
    func testTheEndOfALimitIsAFullMinuteInTheOwnersTime() throws {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        // 08:34:20 GMT, which is 16:34:20 at eight hours ahead and 14:19:20 at five and three quarters.
        let until = Date(timeIntervalSince1970: 1_798_706_060)
        for offset in [28_800, 20_700] {
            // By offset: Foundation on Windows ends the process over some names of zones.
            let zone = try XCTUnwrap(TimeZone(secondsFromGMT: offset))
            NSTimeZone.default = zone
            let clock = Date(timeIntervalSince1970: 1_798_706_100).formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone))
            for time in [until, Date(timeIntervalSince1970: 1_798_706_100)] {
                XCTAssertEqual(words(.limited(until: time), .zhTW), "GitHub 暫時限制這個網路的查詢次數，預計 \(clock) 後可以再試。")
                XCTAssertEqual(words(.limited(until: time), .english), "GitHub is limiting requests from this network. Try again after about \(clock).")
            }
        }
    }

    /// The line may stay on the page for days. Yesterday's time would read as today's, and
    /// an owner who comes back when told to must not be told to wait again.
    func testOnceTheNamedMinuteIsOverTheOwnerCanTryAgain() {
        let until = Date(timeIntervalSince1970: 1_798_706_060), minute = Date(timeIntervalSince1970: 1_798_706_100)
        let over = [InterfaceLanguage.zhTW: "GitHub 先前限制了這個網路的查詢次數，現在可以再試一次。",
                    .english: "GitHub was limiting requests from this network. You can try again now."]
        for (language, over) in over {
            for time in [until, minute.addingTimeInterval(-1)] {
                XCTAssertEqual(words(.limited(until: until), language, at: time), words(.limited(until: until), language), "the minute it names is still to come")
            }
            for time in [minute, minute.addingTimeInterval(86_400)] {
                XCTAssertEqual(words(.limited(until: until), language, at: time), over)
            }
            XCTAssertEqual(UpdateReminders.Status(phase: .limited(until: .now.addingTimeInterval(-3_600)), language: language).text, over)
        }
    }
}
