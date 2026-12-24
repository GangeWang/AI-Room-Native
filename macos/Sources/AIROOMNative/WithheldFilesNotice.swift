import SwiftUI
import AIROOMCore
import AIROOMWording

/// What a work copy of `folder` will leave out, shown wherever a folder is picked, so a
/// missing file is never silent. Files left out for their content can be released by
/// the owner (by content: the release ends when the file changes).
struct WithheldFilesNotice: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    let folder: String
    @State private var files: [WithheldFile] = []
    @State private var failure: String?
    @State private var scanning = false
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    private var path: String { folder.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var kept: [WithheldFile] { files.filter { !archiveStore.archive.settings.isReleased($0) } }

    var body: some View {
        // A real container, never a Group: `.task` on a Group that holds only EmptyView
        // attaches to nothing, and the scan never started.
        VStack(alignment: .leading, spacing: 0) {
            if path.isEmpty {
                Color.clear.frame(width: 0, height: 0)
            } else if scanning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(t("正在檢查資料夾裡有哪些檔不能給成員…", "Checking which files members won't get…"))
                }
                .font(.caption).foregroundStyle(.secondary)
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            } else if !files.isEmpty {
                DisclosureGroup { list } label: { summary }
                    .font(.caption)
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: path) { await scan() }
    }

    private var summary: some View {
        let releasable = files.filter(\.reason.releasable).count
        let released = files.count - kept.count
        var text = t("副本會略過 \(kept.count) 項，成員看不到它們", "Copies leave out \(kept.count) items; members won't see them")
        if releasable > 0 { text += t("（其中 \(releasable) 個可以放行", " (\(releasable) can be released") + (released > 0 ? t("，已放行 \(released) 個）", ", \(released) released)") : t("）", ")")) }
        return Label(text, systemImage: "eye.slash").foregroundStyle(kept.isEmpty ? Color.secondary : Color.orange)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(files) { file in row(file) }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 150)
            Text(t("放行是依檔案內容記住的：檔案一改就要重新放行，而且只影響之後建立的副本。機密檔名（.env、金鑰…）一律不給。",
                   "A release is tied to the file's content: change the file and it must be released again. It applies to copies made from now on. Sensitive names (.env, keys…) are never given."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }

    private func reason(_ value: WithholdReason) -> String {
        switch value {
        case .sensitivePath: return t(value.title, "Sensitive name or folder")
        case .secretContent: return t(value.title, "Looks like a key or password")
        case .tooLargeToScan: return t(value.title, "Too large to check")
        case .toolFolder: return t(value.title, "Dependencies or tool folder")
        }
    }

    private func row(_ file: WithheldFile) -> some View {
        HStack(spacing: 8) {
            Image(systemName: file.isDirectory ? "folder" : "doc")
                .foregroundStyle(.secondary).frame(width: 14)
            Text(file.path + (file.isDirectory ? "/" : ""))
                .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                .help(file.path)
            Spacer(minLength: 8)
            Text(reason(file.reason)).foregroundStyle(.secondary)
            if file.reason.releasable {
                Toggle(t("照樣給成員", "Give anyway"), isOn: Binding(
                    get: { archiveStore.archive.settings.isReleased(file) },
                    set: { model.preferences.setReleased(file, in: path, released: $0) }))
                .toggleStyle(.checkbox).controlSize(.small)
                .disabled(!archiveStore.storage.canEdit)
            } else {
                Image(systemName: "lock.fill").foregroundStyle(.secondary)
                    .help(t("這類檔案一律不給成員", "Never given to members"))
                    .accessibilityLabel(t("一律不給", "Never given"))
            }
        }
        .font(.caption)
    }

    private func scan() async {
        guard !path.isEmpty else { files = []; failure = nil; return }
        var isDirectory: ObjCBool = false
        let expanded = (path as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue else {
            files = []; failure = nil; return
        }
        scanning = true
        let result = await model.survey(folder: path)
        scanning = false
        switch result {
        case .success(let found): files = found; failure = nil
        case .failure(let error): files = []; failure = t("無法檢查這個資料夾：", "Can't check this folder: ")
                + ProjectPresentation(language: archiveStore.archive.settings.language).failure(error)
        }
    }
}
