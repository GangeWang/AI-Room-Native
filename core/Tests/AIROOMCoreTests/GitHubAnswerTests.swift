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

    private func limit(_ status: Int, _ headers: [String: String]) -> GitHubRequestLimit? { GitHubRequestLimit(answer(status, headers), now: now) }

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

    func testRetryAfterCountsSecondsOrNamesADate() {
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

    func testTheLaterOfTwoLimitsHolds() {
        func until(_ wait: String, _ reset: String) -> Date? { limit(403, ["Retry-After": wait, "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": reset])?.until }
        XCTAssertEqual(until("60", "1798705800"), now.addingTimeInterval(1_800))
        XCTAssertEqual(until("3000", "1798705800"), now.addingTimeInterval(3_000))
        XCTAssertEqual(until("soon", "1798705800"), now.addingTimeInterval(1_800), "one that cannot be read leaves the other")
        XCTAssertEqual(until("60", "soon"), now.addingTimeInterval(60))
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

    // MARK: A whole check

    func testACheckTellsALimitFromAnAnswerItCannotUse() async {
        let reset = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + 1_800).rounded())
        let headers = ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "\(Int(reset.timeIntervalSince1970))"]
        for status in [403, 429] {
            let limited = await failure(status, headers)
            XCTAssertEqual(limited as? UpdateCheckError, .limited(until: reset))
        }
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
