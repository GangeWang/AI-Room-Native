import Foundation

/// The two preferences a host keeps between launches. They never belong
/// to a portable export or an owner's saved conversations.
@MainActor
package protocol UpdateReminderHistory: AnyObject {
    var lastUpdateCheck: Date? { get set }
    var skippedUpdateVersion: String? { get set }
}

@MainActor
extension UserDefaults: UpdateReminderHistory {
    package var lastUpdateCheck: Date? {
        get { object(forKey: UpdateReminders.lastCheckKey) as? Date }
        set { set(newValue, forKey: UpdateReminders.lastCheckKey) }
    }

    package var skippedUpdateVersion: String? {
        get { string(forKey: UpdateReminders.skippedKey) }
        set { set(newValue, forKey: UpdateReminders.skippedKey) }
    }
}

/// Tells the owner a newer release is on GitHub. Nothing is downloaded or installed:
/// the reminder only points at the release page.
@MainActor
public final class UpdateReminders {
    /// Keep the language at the time the status changed, even if the setting changes later.
    public struct Status: Equatable, Sendable {
        public enum Phase: Equatable, Sendable {
            case checking
            case unreachable
            /// GitHub can be reached, but takes no more requests from here for now.
            case limited(until: Date?)
            /// GitHub answered without a release this app can use.
            case unusable
            case available(version: String)
            case current(version: String)
        }
        public let phase: Phase
        public let language: InterfaceLanguage
    }

    /// Throws `UpdateCheckError` when GitHub did answer.
    public typealias Fetch = @Sendable () async throws -> ReleaseInfo

    static let lastCheckKey = "AIROOM.lastUpdateCheck"
    static let skippedKey = "AIROOM.skippedUpdate"

    public let currentVersion: String
    private let history: any UpdateReminderHistory
    private let fetch: Fetch
    private let language: @MainActor () -> InterfaceLanguage
    /// The status line; set when a check was announced.
    private let report: @MainActor (Status?) -> Void

    /// Called before any of the state below changes.
    public var onChange: (() -> Void)?
    /// A newer release the owner hasn't skipped.
    public private(set) var available: ReleaseInfo? { willSet { onChange?() } }
    public private(set) var checking = false { willSet { onChange?() } }
    /// The result of the last check the owner asked for.
    public private(set) var status: Status? { willSet { onChange?() } }

    public convenience init(currentVersion: String, defaults: UserDefaults = .standard,
                            fetch: @escaping Fetch = { try await UpdateCheck.fetchLatest() },
                            language: @escaping @MainActor () -> InterfaceLanguage,
                            report: @escaping @MainActor (Status?) -> Void) {
        self.init(currentVersion: currentVersion, history: defaults, fetch: fetch, language: language, report: report)
    }

    package init(currentVersion: String, history: any UpdateReminderHistory, fetch: @escaping Fetch,
                 language: @escaping @MainActor () -> InterfaceLanguage,
                 report: @escaping @MainActor (Status?) -> Void) {
        self.currentVersion = currentVersion
        self.history = history
        self.fetch = fetch
        self.language = language
        self.report = report
    }

    private func setStatus(_ phase: Status.Phase) {
        status = Status(phase: phase, language: language())
    }

    /// Automatic checks run at most once a day while `automatic` allows them; a manual
    /// check always runs and reports its result. `announce` also puts the result on the
    /// status line (used by the menu command).
    public func check(manual: Bool, announce: Bool = false, automatic: Bool, now: Date = .now) {
        if !manual {
            guard automatic,
                  UpdateCheck.isDue(lastChecked: history.lastUpdateCheck, now: now) else { return }
        }
        guard !checking else { return }
        checking = true
        if manual { setStatus(.checking) }
        let fetch = fetch
        Task { [weak self] in
            let result = await Task.detached { try await fetch() }.result
            guard let self else { return }
            self.checking = false
            let release: ReleaseInfo
            do { release = try result.get() } catch {
                if manual { self.setStatus(Self.phase(for: error)) }
                if announce { self.report(self.status) }
                return
            }
            self.history.lastUpdateCheck = now
            let newer = UpdateCheck.isNewer(release.version, than: self.currentVersion)
            // A skipped version stays quiet on automatic checks, not when the owner asks.
            let skipped = self.history.skippedUpdateVersion == release.version
            self.available = newer && (manual || !skipped) ? release : nil
            if manual {
                self.setStatus(newer ? .available(version: release.version) : .current(version: self.currentVersion))
            }
            // A newer version shows as the banner; otherwise say so.
            if announce && !newer { self.report(self.status) }
        }
    }

    private static func phase(for error: any Error) -> Status.Phase {
        switch error as? UpdateCheckError {
        case .limited(let until): .limited(until: until)
        case .unusable: .unusable
        case nil: .unreachable
        }
    }

    /// No reminder for this version again (a later one still shows).
    public func skip() {
        if let version = available?.version { history.skippedUpdateVersion = version }
        available = nil
    }

    /// Hidden until the next check.
    public func dismiss() { available = nil }
}
