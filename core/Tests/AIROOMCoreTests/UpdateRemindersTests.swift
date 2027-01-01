import Foundation
import XCTest
@testable import AIROOMCore

/// When the update reminder asks GitHub, what it shows, and what it remembers.
@MainActor
final class UpdateRemindersTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private var reports: [UpdateReminders.Status?] = []
    private var fetches = 0

    override func setUp() async throws {
        suite = "airoom-update-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        reports = []
        fetches = 0
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func release(_ version: String) -> ReleaseInfo {
        ReleaseInfo(version: version, page: URL(string: "https://example.invalid/\(version)")!)
    }

    private func reminders(answer: ReleaseInfo?, failure: any Error = URLError(.notConnectedToInternet), current: String = "1.0.0") -> UpdateReminders {
        UpdateReminders(currentVersion: current, defaults: defaults,
                        fetch: { [unowned self] in
                            await MainActor.run { fetches += 1 }
                            guard let answer else { throw failure }
                            return answer
                        },
                        language: { .english }, report: { [unowned self] in reports.append($0) })
    }

    private func settle(_ updates: UpdateReminders) async {
        for _ in 0..<2_000 where updates.checking { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertFalse(updates.checking)
    }

    func testAutomaticChecksRunOnlyWhenAllowedAndAtMostOnceADay() async {
        let updates = reminders(answer: release("1.1.0"))
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        updates.check(manual: false, automatic: false, now: now)
        XCTAssertFalse(updates.checking, "the setting is off")
        updates.check(manual: false, automatic: true, now: now)
        await settle(updates)
        XCTAssertEqual(updates.available?.version, "1.1.0")
        XCTAssertNil(updates.status, "an automatic check leaves the status line alone")
        updates.check(manual: false, automatic: true, now: now.addingTimeInterval(3_600))
        await settle(updates)
        XCTAssertEqual(fetches, 1, "not again within the day")
        XCTAssertEqual(defaults.object(forKey: "AIROOM.lastUpdateCheck") as? Date, now)
    }

    func testASkippedVersionStaysQuietUntilTheOwnerAsks() async {
        let updates = reminders(answer: release("1.1.0"))
        updates.check(manual: true, automatic: true)
        await settle(updates)
        updates.skip()
        XCTAssertNil(updates.available)
        XCTAssertEqual(defaults.string(forKey: "AIROOM.skippedUpdate"), "1.1.0")
        defaults.removeObject(forKey: "AIROOM.lastUpdateCheck")
        updates.check(manual: false, automatic: true)
        await settle(updates)
        XCTAssertNil(updates.available, "skipped on automatic checks")
        updates.check(manual: true, automatic: true)
        await settle(updates)
        XCTAssertEqual(updates.available?.version, "1.1.0", "shown again when asked")
        XCTAssertEqual(updates.status, .init(phase: .available(version: "1.1.0"), language: .english))
    }

    func testAnAnnouncedCheckReportsBeingUpToDateOrOffline() async {
        let current = reminders(answer: release("1.0.0"))
        current.check(manual: true, announce: true, automatic: true)
        XCTAssertEqual(current.status, .init(phase: .checking, language: .english))
        await settle(current)
        XCTAssertNil(current.available)
        let offline = reminders(answer: nil)
        offline.check(manual: true, announce: true, automatic: true)
        await settle(offline)
        XCTAssertEqual(reports, [.init(phase: .current(version: "1.0.0"), language: .english),
                                 .init(phase: .unreachable, language: .english)])
    }

    /// Every way a check can end without a release, and what the owner is told when they asked.
    private var failures: [(any Error, UpdateReminders.Status.Phase)] {
        let until = Date(timeIntervalSince1970: 2_000_001_800)
        return [(UpdateCheckError.limited(until: until), .limited(until: until)), (UpdateCheckError.limited(until: nil), .limited(until: nil)),
                (UpdateCheckError.unusable, .unusable), (URLError(.notConnectedToInternet), .unreachable), (URLError(.timedOut), .unreachable),
                (URLError(.cancelled), .unreachable), (CancellationError(), .unreachable)]
    }

    func testACheckTheOwnerAskedForSaysWhyItFailed() async {
        for (error, phase) in failures {
            reports = []
            let updates = reminders(answer: nil, failure: error)
            updates.check(manual: true, automatic: false)
            await settle(updates)
            XCTAssertEqual(updates.status, .init(phase: phase, language: .english))
            XCTAssertEqual(reports, [], "nothing pops up over the settings page")
            updates.check(manual: true, announce: true, automatic: false)
            await settle(updates)
            XCTAssertEqual(reports, [.init(phase: phase, language: .english)])
        }
    }

    /// A limited answer is one more failed check: it says nothing, saves nothing, and leaves the
    /// next automatic check where a missing connection leaves it.
    func testAFailedAutomaticCheckStaysQuietAndLeavesTheScheduleAlone() async {
        let now = Date(timeIntervalSince1970: 2_000_000_000), dayBefore = now.addingTimeInterval(-90_000)
        defaults.set(dayBefore, forKey: "AIROOM.lastUpdateCheck")
        defaults.set("1.1.0", forKey: "AIROOM.skippedUpdate")
        for (error, _) in failures {
            fetches = 0
            let updates = reminders(answer: nil, failure: error)
            updates.check(manual: false, automatic: true, now: now)
            await settle(updates)
            XCTAssertNil(updates.status)
            XCTAssertNil(updates.available)
            XCTAssertEqual(reports, [])
            XCTAssertEqual(fetches, 1, "one check is one request, with no retry of its own")
            XCTAssertEqual(defaults.object(forKey: "AIROOM.lastUpdateCheck") as? Date, dayBefore, "only an answer counts as the day's check")
            XCTAssertEqual(defaults.string(forKey: "AIROOM.skippedUpdate"), "1.1.0")
            XCTAssertEqual(Set((defaults.persistentDomain(forName: suite) ?? [:]).keys), ["AIROOM.lastUpdateCheck", "AIROOM.skippedUpdate"])
        }
        let checked = reminders(answer: release("1.0.0"))
        checked.check(manual: false, automatic: true, now: now)
        await settle(checked)
        let limited = reminders(answer: nil, failure: UpdateCheckError.limited(until: now))
        fetches = 0
        limited.check(manual: false, automatic: true, now: now.addingTimeInterval(3_600))
        XCTAssertFalse(limited.checking, "the day's check is done")
        XCTAssertEqual(fetches, 0)
    }
}
