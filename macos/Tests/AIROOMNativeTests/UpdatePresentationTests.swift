import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class UpdatePresentationTests: XCTestCase {
    func testAnnouncedResultsKeepTheLanguageAtCompletion() async throws {
        let suite = "updates-output-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let version = ReleaseInfo(version: "1.0.0", page: URL(string: "https://example.invalid/fixture")!)
        var language = InterfaceLanguage.english
        var reports: [String?] = []
        let reminders = UpdateReminders(currentVersion: "1.0.0", defaults: defaults, fetch: { version },
                                        language: { language }, report: { reports.append($0?.text) })
        reminders.check(manual: true, announce: true, automatic: false)
        XCTAssertEqual(reminders.status?.text, "Checking…")
        language = .zhTW
        let deadline = ContinuousClock.now + .seconds(5)
        while reminders.checking && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(reminders.checking)
        language = .english
        XCTAssertEqual(reminders.status?.text, "已是最新版本（1.0.0）。")
        XCTAssertEqual(reports, ["已是最新版本（1.0.0）。"])
        XCTAssertEqual(UpdateReminders.Status(phase: .current(version: "1.0.0"), language: .english).text, "You're up to date (1.0.0).")
        XCTAssertEqual(UpdateReminders.Status(phase: .unreachable, language: .english).text, "Couldn't reach GitHub. Try again later.")
        XCTAssertEqual(UpdateReminders.Status(phase: .available(version: "1.1.0"), language: .english).text, "Version 1.1.0 is available.")
    }
}
