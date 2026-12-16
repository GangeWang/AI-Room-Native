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

    private func reminders(answer: ReleaseInfo?, current: String = "1.0.0") -> UpdateReminders {
        UpdateReminders(currentVersion: current, defaults: defaults,
                        fetch: { [unowned self] in await MainActor.run { fetches += 1 }; return answer },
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
}
