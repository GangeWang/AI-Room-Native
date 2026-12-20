import SwiftUI
import AppKit
import AIROOMCore

/// The update reminder as the views see it; `UpdateReminders` in core decides what to show.
extension WorkbenchModel {
    static var bundleVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Automatic checks run at most once a day while the setting is on; a manual
    /// check always runs and reports its result.
    /// `announce` also pops the result up (used by the menu command).
    func checkForUpdates(manual: Bool, announce: Bool = false, now: Date = .now) {
        updates.service.check(manual: manual, announce: announce, automatic: lifecycle.host.isLoaded && archiveStore.archive.settings.checkForUpdates, now: now)
    }

    /// Opens the release page in the browser; the owner downloads and installs it.
    func openUpdatePage() {
        NSWorkspace.shared.open(updates.service.available?.page ?? UpdateCheck.releasesPage)
    }

    /// No reminder for this version again (a later one still shows).
    func skipUpdate() { updates.service.skip() }

    func dismissUpdate() { updates.service.dismiss() }
}

/// The strip above every page when a newer release exists.
struct UpdateBanner: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @EnvironmentObject private var updateStore: ServiceStore<UpdateReminders>
    let release: ReleaseInfo
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(StudioTheme.orange)
            Text(t("有新版本 \(release.version)（目前 \(updateStore.service.currentVersion)）。下載 DMG 後拖進「應用程式」取代即可，資料會保留。",
                   "Version \(release.version) is available (you have \(updateStore.service.currentVersion)). Download the DMG and replace the app; your data stays."))
                .font(.callout).lineLimit(2)
            Spacer(minLength: 8)
            Button(t("前往下載", "Download")) { model.openUpdatePage() }.buttonStyle(.studioPrimary)
            Button(t("略過這版", "Skip this version")) { model.skipUpdate() }
            Button { model.dismissUpdate() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help(t("稍後再提醒", "Remind me later"))
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(StudioTheme.orange.opacity(0.12))
    }
}

/// Settings → 工作台: the update reminder's switch and a manual check.
struct UpdateSettingsPanel: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @EnvironmentObject private var updateStore: ServiceStore<UpdateReminders>
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    var body: some View {
        StudioPanel {
            VStack(alignment: .leading, spacing: 10) {
                Label(t("版本與更新", "Version & Updates"), systemImage: "arrow.down.circle").font(.headline)
                Text(t("目前版本 \(updateStore.service.currentVersion)", "Current version \(updateStore.service.currentVersion)")).font(.callout)
                Toggle(t("每天檢查一次 GitHub 上有沒有新版本", "Check GitHub for a new version once a day"),
                       isOn: Binding(get: { archiveStore.archive.settings.checkForUpdates },
                                     set: { model.preferences.setCheckForUpdates($0) }))
                    .toggleStyle(.switch)
                    .disabled(!archiveStore.storage.canEdit)
                HStack(spacing: 10) {
                    Button(t("立即檢查", "Check Now")) { model.checkForUpdates(manual: true) }
                        .disabled(updateStore.service.checking)
                    if updateStore.service.checking { ProgressView().controlSize(.small) }
                    if let status = updateStore.service.status?.text { Text(status).font(.caption).foregroundStyle(.secondary) }
                    if updateStore.service.available != nil {
                        Button(t("前往下載", "Download")) { model.openUpdatePage() }
                    }
                }
                Text(t("只讀取 GitHub 公開的最新版本資訊，不會傳送你的任何資料，也不會自動下載或安裝。",
                       "Only reads GitHub's public latest-release record. Nothing about you is sent, and nothing is downloaded or installed automatically."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
