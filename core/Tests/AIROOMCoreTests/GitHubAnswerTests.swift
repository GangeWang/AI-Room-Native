import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AIROOMCore

/// What the look for updates makes of GitHub's answers, and of getting none. Every answer is made up here.
final class GitHubAnswerTests: XCTestCase {
    /// 2026-12-31 08:00:00 GMT
    private let now = Date(timeIntervalSince1970: 1_798_704_000)

    private func answer(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: UpdateCheck.releasesAPI, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    private func limit(_ status: Int, _ headers: [String: String], body: String = #"{"message":"no"}"#, at time: Date? = nil) -> GitHubRequestLimit? {
        GitHubRequestLimit(answer(status, headers), body: Data(body.utf8), now: time ?? now)
    }

    /// What a whole check throws, or nil when it finds a release.
    private func failure(_ status: Int, _ headers: [String: String] = [:], body: String = #"{"message":"no"}"#) async -> (any Error)? {
        do {
            _ = try await UpdateCheck.latest(of: .macOS, timeout: 10) { [answer] _ in (Data(body.utf8), answer(status, headers)) }
            return nil
        } catch { return error }
    }

    private func release(_ tag: String, _ file: String) -> String {
        let base = "https://github.com/\(UpdateCheck.repository)/releases"
        return #"[{"tag_name":"\#(tag)","html_url":"\#(base)/tag/\#(tag)","assets":[{"browser_download_url":"\#(base)/download/\#(tag)/\#(file)"}]}]"#
    }

    // MARK: Limits

    func testAUsedUpAllowanceEndsWhenItResets() {
        let headers = [["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1798705800"],
                       ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "1798705800"],
                       ["X-RATELIMIT-REMAINING": " 0 ", "X-RATELIMIT-RESET": " 1798705800 "]]
        for status in [403, 429] {
            for headers in headers {
                XCTAssertEqual(limit(status, headers)?.until, now.addingTimeInterval(1_800), "\(status) \(headers)")
            }
        }
    }

    func testRetryAfterCountsSecondsOrNamesADate() throws {
        // A date in a header is GMT, wherever this computer is.
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        NSTimeZone.default = try XCTUnwrap(TimeZone(secondsFromGMT: 28_800))
        for status in [403, 429] {
            for name in ["Retry-After", "retry-after", "RETRY-AFTER"] {
                XCTAssertEqual(limit(status, [name: "90"])?.until, now.addingTimeInterval(90))
                XCTAssertEqual(limit(status, [name: "Thu, 31 Dec 2026 08:05:30 GMT"])?.until, now.addingTimeInterval(330))
            }
            // The hourly allowance is not used up, so its reset says nothing about this limit.
            XCTAssertEqual(limit(status, ["Retry-After": "90", "X-RateLimit-Remaining": "41", "X-RateLimit-Reset": "1798705800"])?.until,
                           now.addingTimeInterval(90))
        }
    }

    /// GitHub names a moment by its own clock. The owner reads the one on this computer.
    func testAWrongClockOnThisComputerDoesNotChangeTheWait() {
        // This computer says 08:00. The limit always ends half an hour after the answer.
        let clocks = [("Thu, 31 Dec 2026 08:00:00 GMT", 0), ("Thu, 31 Dec 2026 10:00:00 GMT", 7_200), ("Thu, 31 Dec 2026 07:00:00 GMT", -3_600),
                      ("Sat, 02 Jan 2027 08:00:00 GMT", 172_800)]
        for (date, ahead) in clocks {
            XCTAssertEqual(limit(403, ["Date": date, "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "\(1_798_705_800 + ahead)"])?.until,
                           now.addingTimeInterval(1_800), date)
            XCTAssertEqual(limit(403, ["Date": date, "Retry-After": "90"])?.until, now.addingTimeInterval(90), "seconds need no clock")
        }
        XCTAssertEqual(limit(403, ["Date": "Thu, 31 Dec 2026 10:00:00 GMT", "Retry-After": "Thu, 31 Dec 2026 10:05:30 GMT"])?.until,
                       now.addingTimeInterval(330))
        for date in ["", "today", "1798704000"] {
            XCTAssertEqual(limit(403, ["Date": date, "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1798705800"])?.until,
                           now.addingTimeInterval(1_800), "one that cannot be read changes nothing")
        }
    }

    func testTheLaterOfTwoLimitsHolds() {
        func until(_ wait: String, _ reset: String) -> Date? { limit(403, ["Retry-After": wait, "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": reset])?.until }
        XCTAssertEqual(until("60", "1798705800"), now.addingTimeInterval(1_800))
        XCTAssertEqual(until("3000", "1798705800"), now.addingTimeInterval(3_000))
        XCTAssertEqual(until("soon", "1798705800"), now.addingTimeInterval(1_800), "one that cannot be read leaves the other")
        XCTAssertEqual(until("60", "soon"), now.addingTimeInterval(60))
    }

    /// The shorter limit must not stand for both: the owner would be told to try again while the other still holds.
    func testALimitTooFarOffToNameIsNotReplacedByAShorterOne() {
        func both(_ wait: String, _ reset: String) -> GitHubRequestLimit? { limit(403, ["Retry-After": wait, "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": reset]) }
        for wait in ["86400", "86401", "Fri, 01 Jan 2027 08:00:00 GMT", "Fri, 01 Jan 2027 08:00:01 GMT"] {
            XCTAssertEqual(both(wait, "1798705800"), limit(429, [:]), "wait \(wait)")
        }
        for reset in ["1798790400", "1798790401", "1798705800000"] {
            XCTAssertEqual(both("60", reset), limit(429, [:]), "reset \(reset)")
        }
        XCTAssertEqual(both("86399", "1798705800")?.until, now.addingTimeInterval(86_399), "the last one that is named")
        XCTAssertEqual(both("60", "1798700400")?.until, now.addingTimeInterval(60), "one that has passed leaves the other")
    }

    /// This computer's clock is rarely on a full second. GitHub's answer came at 08:00:00 by its own.
    func testAFractionOfASecondDoesNotMoveTheEdges() {
        for fraction in [0.1, 0.25, 0.4, 0.7, 0.9, -0.1, -0.3, 7_200.6] {
            let time = now.addingTimeInterval(fraction)
            func until(_ seconds: Int) -> Date? {
                limit(403, ["Date": "Thu, 31 Dec 2026 08:00:00 GMT", "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "\(1_798_704_000 + seconds)"], at: time)?.until
            }
            XCTAssertNil(until(0), "\(fraction): over")
            XCTAssertEqual(until(1)?.timeIntervalSince(time) ?? 0, 1, accuracy: 0.001, "\(fraction)")
            XCTAssertEqual(until(86_399)?.timeIntervalSince(time) ?? 0, 86_399, accuracy: 0.001, "\(fraction)")
            XCTAssertNil(until(86_400), "\(fraction): a day away")
        }
    }

    /// The limit is still known; only its time is left out.
    func testATimeThatCannotBeRightIsLeftOut() {
        let past = "1798700400", nowhere = ["", "soon", "-1", "0", "NaN", "inf", "1e300", "12.5", "0x10", "99999999999999999999"]
        for reset in nowhere + [past, "1798704000", "1798705800000", "\(Int.max)", "\(Int.min)"] {
            XCTAssertEqual(limit(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": reset]), limit(429, [:]), "reset \(reset)")
        }
        for wait in nowhere + ["-90", "86400", "\(Int.max)", "\(Int.min)", "Thu, 31 Dec 2026 07:59:00 GMT", "Fri, 31 Dec 9999 23:59:59 GMT", "Thu, 41 Dec 2026 08:05:30 GMT"] {
            XCTAssertEqual(limit(403, ["Retry-After": wait]), limit(429, [:]), "wait \(wait)")
        }
        XCTAssertEqual(limit(403, ["X-RateLimit-Remaining": "0"]), limit(429, [:]))
        XCTAssertNotNil(limit(429, [:]))
        XCTAssertNil(limit(429, [:])?.until)
    }

    func testOnlyARefusalThatSpeaksOfALimitIsOne() {
        for headers in [[:], ["X-RateLimit-Remaining": "41", "X-RateLimit-Reset": "1798705800"], ["X-RateLimit-Reset": "1798705800"],
                        ["X-RateLimit-Remaining": ""], ["X-RateLimit-Remaining": "none"]] {
            XCTAssertNil(limit(403, headers), "\(headers)")
        }
        // GitHub may well say when to come back, or count down to zero, without a limit in the way.
        for status in [200, 301, 401, 404, 500, 502, 503] {
            XCTAssertNil(limit(status, ["Retry-After": "90", "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1798705800"]), "\(status)")
        }
    }

    /// GitHub's words for a limit on bursts that came without a header.
    func testAMessageAboutTheLimitIsEnoughForARefusal() {
        let words = #"{"message":"You have exceeded a secondary rate limit. Please wait a few minutes before you try again."}"#
        let plenty = ["X-RateLimit-Remaining": "57", "X-RateLimit-Reset": "1798705800"]
        for headers in [[:], plenty] {
            XCTAssertEqual(limit(403, headers, body: words), limit(429, [:]), "known, with no time")
            XCTAssertEqual(limit(403, headers, body: #"{"message":"API Rate Limit exceeded"}"#), limit(429, [:]), "however it is capitalized")
        }
        for status in [200, 401, 404, 500, 503] { XCTAssertNil(limit(status, plenty, body: words), "\(status)") }
        // Anything else that turns the owner away, or a page that is not GitHub's.
        for body in ["", "rate limit", "<html>rate limit</html>", #"["rate limit"]"#, #"{"message":7}"#, #"{"documentation_url":"rate limit"}"#,
                     #"{"message":"Resource not accessible"}"#] {
            XCTAssertNil(limit(403, plenty, body: body), body)
        }
    }

    // MARK: A whole check

    func testACheckTellsALimitFromAnAnswerItCannotUse() async {
        let reset = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + 1_800).rounded())
        let headers = ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "\(Int(reset.timeIntervalSince1970))"]
        for status in [403, 429] {
            let limited = await failure(status, headers)
            XCTAssertEqual(limited as? UpdateCheckError, .limited(until: reset))
        }
        let named = await failure(403, body: #"{"message":"You have exceeded a secondary rate limit."}"#)
        XCTAssertEqual(named as? UpdateCheckError, .limited(until: nil))
        let untimed = await failure(429)
        XCTAssertEqual(untimed as? UpdateCheckError, .limited(until: nil))
        for status in [401, 403, 404, 500, 503] {
            let refused = await failure(status, body: release("macos-v1.2.3", "AI-Room.dmg"))
            XCTAssertEqual(refused as? UpdateCheckError, .unusable, "\(status)")
        }
        for body in ["", "[{", "<html></html>", #"{"message":"moved"}"#, "[]", release("windows-v9.9.9", "AI-Room.zip")] {
            let empty = await failure(200, body: body)
            XCTAssertEqual(empty as? UpdateCheckError, .unusable, body)
        }
    }

    func testTheLastAllowedRequestStillBringsItsRelease() async throws {
        var requests: [URLRequest] = []
        let found = try await UpdateCheck.latest(of: .macOS, timeout: 7) { [answer] in
            requests.append($0)
            return (Data(release("macos-v1.2.3", "AI-Room.dmg").utf8), answer(200, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1798705800"]))
        }
        XCTAssertEqual(found.version, "1.2.3")
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url, UpdateCheck.releasesAPI)
        XCTAssertEqual(requests[0].timeoutInterval, 7)
        XCTAssertEqual(requests[0].allHTTPHeaderFields, ["Accept": "application/vnd.github+json", "User-Agent": "AIROOM-Native"])
    }

    func testEachAppFindsItsOwnReleaseInTheSharedList() async throws {
        let list = "[" + [release("macos-v1.2.3", "AI-Room.dmg"), release("windows-v0.4.0", "AI-Room.zip")]
            .map { $0.dropFirst().dropLast() }.joined(separator: ",") + "]"
        for (kind, version) in [(ReleaseKind.macOS, "1.2.3"), (.windows, "0.4.0")] {
            let found = try await UpdateCheck.latest(of: kind, timeout: 10) { [answer] _ in (Data(list.utf8), answer(200, [:])) }
            XCTAssertEqual(found.version, version)
        }
    }

    func testNoAnswerKeepsTheReasonOfTheConnection() async {
        func check(_ error: any Error) async -> (any Error)? {
            do { _ = try await UpdateCheck.latest(of: .windows, timeout: 10) { _ in throw error }; return nil } catch { return error }
        }
        for code in [URLError.Code.notConnectedToInternet, .timedOut, .cannotFindHost, .cancelled] {
            let error = await check(URLError(code))
            XCTAssertEqual((error as? URLError)?.code, code)
        }
        let cancelled = await check(CancellationError())
        XCTAssertTrue(cancelled is CancellationError)
        // Not an answer over HTTP at all.
        do {
            _ = try await UpdateCheck.latest(of: .macOS, timeout: 10) { _ in
                (Data(), URLResponse(url: UpdateCheck.releasesAPI, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
            }
            XCTFail("taken for a release")
        } catch { XCTAssertEqual(error as? UpdateCheckError, .unusable) }
    }
}
