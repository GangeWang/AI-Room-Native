import Foundation

/// Tells the owner a newer release is on GitHub. Nothing is downloaded or installed:
/// the reminder only points at the release page.
@MainActor
public final class UpdateReminders {
    public typealias Fetch = @Sendable () async -> ReleaseInfo?

    static let lastCheckKey = "AIROOM.lastUpdateCheck"
    static let skippedKey = "AIROOM.skippedUpdate"

    public let currentVersion: String
    private let defaults: UserDefaults
    private let fetch: Fetch
    private let language: @MainActor () -> InterfaceLanguage
    /// The status line; set when a check was announced.
    private let report: @MainActor (String?) -> Void

    /// Called before any of the state below changes.
    public var onChange: (() -> Void)?
    /// A newer release the owner hasn't skipped.
    public private(set) var available: ReleaseInfo? { willSet { onChange?() } }
    public private(set) var checking = false { willSet { onChange?() } }
    /// The result of the last check the owner asked for.
    public private(set) var status: String? { willSet { onChange?() } }

    public init(currentVersion: String, defaults: UserDefaults = .standard,
                fetch: @escaping Fetch = { try? await UpdateCheck.fetchLatest() },
                language: @escaping @MainActor () -> InterfaceLanguage,
                report: @escaping @MainActor (String?) -> Void) {
        self.currentVersion = currentVersion
        self.defaults = defaults
        self.fetch = fetch
        self.language = language
        self.report = report
    }

    private func tr(_ zh: String, _ en: String) -> String { language() == .english ? en : zh }

    /// Automatic checks run at most once a day while `automatic` allows them; a manual
    /// check always runs and reports its result. `announce` also puts the result on the
    /// status line (used by the menu command).
    public func check(manual: Bool, announce: Bool = false, automatic: Bool, now: Date = .now) {
        if !manual {
            guard automatic,
                  UpdateCheck.isDue(lastChecked: defaults.object(forKey: Self.lastCheckKey) as? Date, now: now) else { return }
        }
        guard !checking else { return }
        checking = true
        if manual { status = tr("正在檢查……", "Checking…") }
        let fetch = fetch
        Task { [weak self] in
            let result = await Task.detached { await fetch() }.value
            guard let self else { return }
            self.checking = false
            guard let release = result else {
                if manual { self.status = self.tr("無法連到 GitHub，請稍後再試。", "Couldn't reach GitHub. Try again later.") }
                if announce { self.report(self.status) }
                return
            }
            self.defaults.set(now, forKey: Self.lastCheckKey)
            let newer = UpdateCheck.isNewer(release.version, than: self.currentVersion)
            // A skipped version stays quiet on automatic checks, not when the owner asks.
            let skipped = self.defaults.string(forKey: Self.skippedKey) == release.version
            self.available = newer && (manual || !skipped) ? release : nil
            if manual {
                self.status = newer
                    ? self.tr("有新版本 \(release.version)。", "Version \(release.version) is available.")
                    : self.tr("已是最新版本（\(self.currentVersion)）。", "You're up to date (\(self.currentVersion)).")
            }
            // A newer version shows as the banner; otherwise say so.
            if announce && !newer { self.report(self.status) }
        }
    }

    /// No reminder for this version again (a later one still shows).
    public func skip() {
        if let version = available?.version { defaults.set(version, forKey: Self.skippedKey) }
        available = nil
    }

    /// Hidden until the next check.
    public func dismiss() { available = nil }
}
