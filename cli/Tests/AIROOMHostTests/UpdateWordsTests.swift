@testable import AIROOMCore
import AIROOMWording
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest

/// The line both settings pages and the Mac's menu show after a look for updates.
final class UpdateWordsTests: XCTestCase {
    /// 2026-12-31 08:00:00 GMT
    private let now = Date(timeIntervalSince1970: 1_798_704_000)

    private typealias Phase = UpdateReminders.Status.Phase

    private func words(_ phase: Phase, _ language: InterfaceLanguage, at time: Date? = nil) -> String {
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

    /// The hour that has passed is not the end of the limit when the other one lasts a day.
    func testAShorterLimitThatIsOverDoesNotInviteAnotherTry() throws {
        let headers = ["Retry-After": "86400", "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1798705800"]
        let answer = try XCTUnwrap(HTTPURLResponse(url: UpdateCheck.releasesAPI, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: headers))
        let limit = try XCTUnwrap(GitHubRequestLimit(answer, body: Data(), now: now))
        for language in InterfaceLanguage.allCases {
            for seconds in [0, 1_801, 86_399] {
                XCTAssertEqual(words(.limited(until: limit.until), language, at: now.addingTimeInterval(Double(seconds))), words(.limited(until: nil), language))
            }
        }
    }

    /// 16:00 tomorrow would read as now, and 00:30 as long over.
    func testATimeOnAnotherDayComesWithItsDate() throws {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        // 08:00 GMT is 16:00 here.
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 28_800))
        NSTimeZone.default = zone
        let time = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)
        func expect(_ shown: String, after seconds: Double, line: UInt = #line) {
            let until = Phase.limited(until: now.addingTimeInterval(seconds))
            XCTAssertEqual(words(until, .zhTW), "GitHub 暫時限制這個網路的查詢次數，預計 \(shown) 後可以再試。", line: line)
            XCTAssertEqual(words(until, .english), "GitHub is limiting requests from this network. Try again after about \(shown).", line: line)
        }
        for (seconds, minute) in [(86_399.0, 86_400.0), (30_600, 30_600), (28_800, 28_800), (28_741, 28_800)] {
            let end = now.addingTimeInterval(minute), shown = end.formatted(time.month().day())
            XCTAssertNotEqual(shown, end.formatted(time))
            expect(shown, after: seconds)
        }
        // 23:59 is still today.
        expect(now.addingTimeInterval(28_740).formatted(time), after: 28_740)
        // Once that day has come, the time is enough.
        let until = now.addingTimeInterval(30_600)
        XCTAssertEqual(words(.limited(until: until), .english, at: now.addingTimeInterval(28_800)),
                       "GitHub is limiting requests from this network. Try again after about \(until.formatted(time)).")
    }

    /// New York sets its clocks back at 02:00 on 2026-11-01 and ahead at 02:00 on 2027-03-14.
    func testAWaitAcrossAClockChangeIsALength() throws {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        NSTimeZone.default = zone
        // 01:45, a quarter of an hour before the change.
        let autumn = Date(timeIntervalSince1970: 1_793_511_900), spring = Date(timeIntervalSince1970: 1_805_006_700)
        XCTAssertEqual(zone.secondsFromGMT(for: autumn), -14_400)
        XCTAssertEqual(zone.secondsFromGMT(for: spring), -18_000)
        for start in [autumn, spring] {
            for (seconds, chinese, english) in [(2_700.0, "45 分鐘", "45 min"), (2_641, "45 分鐘", "45 min"), (3_600, "1 小時", "1 h"),
                                                (5_400, "1 小時 30 分鐘", "1 h 30 min"), (86_399, "24 小時", "24 h")] {
                let until = Phase.limited(until: start.addingTimeInterval(seconds))
                XCTAssertEqual(words(until, .zhTW, at: start), "GitHub 暫時限制這個網路的查詢次數，預計 \(chinese)後可以再試。")
                XCTAssertEqual(words(until, .english, at: start), "GitHub is limiting requests from this network. Try again in about \(english).")
            }
        }
        // The length counts from the end itself, whatever second it is now, and is never nothing.
        for start in [autumn.addingTimeInterval(899), spring.addingTimeInterval(899)] {
            for (seconds, chinese, english) in [(0.5, "1 分鐘", "1 min"), (2.0, "1 分鐘", "1 min"), (60, "1 分鐘", "1 min"), (61, "2 分鐘", "2 min"),
                                                (2_700, "45 分鐘", "45 min"), (3_600, "1 小時", "1 h"), (86_399, "24 小時", "24 h")] {
                let until = Phase.limited(until: start.addingTimeInterval(seconds))
                XCTAssertEqual(words(until, .zhTW, at: start), "GitHub 暫時限制這個網路的查詢次數，預計 \(chinese)後可以再試。")
                XCTAssertEqual(words(until, .english, at: start), "GitHub is limiting requests from this network. Try again in about \(english).")
            }
            // Over, but not by the minute that stands for it.
            XCTAssertEqual(words(.limited(until: start.addingTimeInterval(-0.5)), .english, at: start), "GitHub is limiting requests from this network. Try again in about 1 min.")
        }
        // 01:30 comes twice that night. Before the first and after the change it can be named, and once it is over it is over.
        let time = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone), second = autumn.addingTimeInterval(2_700)
        for (until, moment) in [(autumn.addingTimeInterval(-900), autumn.addingTimeInterval(-3_600)), (second, autumn.addingTimeInterval(900))] {
            XCTAssertEqual(words(.limited(until: until), .english, at: moment),
                           "GitHub is limiting requests from this network. Try again after about \(until.formatted(time)).")
        }
        XCTAssertEqual(words(.limited(until: second), .english, at: second.addingTimeInterval(-1)),
                       "GitHub is limiting requests from this network. Try again after about \(second.formatted(time)).")
        XCTAssertEqual(words(.limited(until: second), .english, at: second), "GitHub was limiting requests from this network. You can try again now.")
    }

    /// Lord Howe Island sets its clocks back by only half an hour, at 02:00 on 2027-04-04.
    func testAClockChangeOfHalfAnHourIsOneToo() throws {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        let zone = try XCTUnwrap(TimeZone(identifier: "Australia/Lord_Howe"))
        NSTimeZone.default = zone
        let change = Date(timeIntervalSince1970: 1_806_764_400)
        XCTAssertEqual(zone.secondsFromGMT(for: change.addingTimeInterval(-1)), 39_600)
        XCTAssertEqual(zone.secondsFromGMT(for: change), 37_800)
        for (before, seconds, chinese, english) in [(1.0, 2.0, "1 分鐘", "1 min"), (1, 60, "1 分鐘", "1 min"), (1, 1_800, "30 分鐘", "30 min"),
                                                    (900, 2_700, "45 分鐘", "45 min"), (1, 86_399, "24 小時", "24 h")] {
            let start = change.addingTimeInterval(-before), until = Phase.limited(until: start.addingTimeInterval(seconds))
            XCTAssertEqual(words(until, .zhTW, at: start), "GitHub 暫時限制這個網路的查詢次數，預計 \(chinese)後可以再試。")
            XCTAssertEqual(words(until, .english, at: start), "GitHub is limiting requests from this network. Try again in about \(english).")
        }
    }
}
