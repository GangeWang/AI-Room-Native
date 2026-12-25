import SwiftUI
import AIROOMCore
import AIROOMWording

/// Before the branch goes back: what it carries, where it goes, and what
/// happens to the room. Nothing leaves the Mac until the owner presses the button.
struct CommandRoomDeliverySheet: View {
    @ObservedObject var store: CommandRoomStore
    let room: CommandRoom
    @Environment(\.dismiss) private var dismiss
    @State private var plan: CommandDeliveryPlan?
    @State private var loadError: String?
    @State private var previousPlan: CommandDeliveryPlan?
    @State private var push = true
    @State private var openPullRequest = true
    @State private var title = ""
    @State private var description = ""
    @State private var working = false
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }

    static func cancelShortcut(working: Bool) -> KeyboardShortcut? {
        working ? nil : .cancelAction
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(t("交回分支", "Hand Back the Branch")).font(.title3.weight(.semibold))
                .padding([.horizontal, .top], 20).padding(.bottom, 12)
            Divider()
            if let previousPlan, let plan {
                note(previewChanges(from: previousPlan, to: plan))
                    .padding(.horizontal, 20).padding(.top, 12)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let loadError {
                        Label(loadError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .textSelection(.enabled)
                        if plan == nil { Button(t("重新查看", "Review again")) { Task { await load() } } }
                    }
                    if let plan { content(plan) }
                    else if loadError == nil {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                }
                .padding(20)
            }
            Divider()
            HStack {
                Text(t("按下「交回」才會停止工作，並核對最新的交回內容。",
                       "Hand Back stops the room and verifies the latest delivery details."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                if working { ProgressView().controlSize(.small) }
                Button(working ? t("中止", "Stop") : t("取消", "Cancel")) {
                    if working { store.stop(room.id) } else { dismiss() }
                }
                .keyboardShortcut(Self.cancelShortcut(working: working))
                Button(t("交回", "Hand Back"), action: deliver)
                    .buttonStyle(.studioPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || plan == nil || plan?.commits.isEmpty == true
                              || plan.map(pullRequestOn) == true && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 620, height: 640)
        .interactiveDismissDisabled(working)
        .task { await load() }
    }

    @ViewBuilder private func content(_ plan: CommandDeliveryPlan) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text(t("分支", "Branch")).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                Text(plan.branch).font(.callout.monospaced()).textSelection(.enabled)
            }
            GridRow {
                Text(t("遠端", "Remote")).foregroundStyle(.secondary)
                Text(plan.pushDestinations.isEmpty
                     ? t("沒有 origin，只會交回本機 repo。", "No origin: the branch only goes to your local repository.")
                     : plan.pushDestinations.joined(separator: "\n"))
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
            GridRow {
                Text(t("改動", "Changes")).foregroundStyle(.secondary)
                Text(t("\(plan.commits.count) 個 commit，\(plan.files.count) 個檔案", "\(plan.commits.count) commits, \(plan.files.count) files"))
                    .monospacedDigit()
            }
        }
        .font(.callout)

        if plan.commits.isEmpty {
            Label(t("這間指揮室還沒有任何 commit，沒有東西可以交回。", "This room has no commits yet: there is nothing to hand back."),
                  systemImage: "tray").foregroundStyle(.secondary)
        }
        if plan.branchExists {
            note(t("你的 repo 已經有 \(plan.branch)。只有它和這間指揮室的最新 commit 一樣時才會繼續；不一樣就會停下，不會覆蓋。",
                   "Your repository already has \(plan.branch). Delivery goes on only if it matches this room's latest commit; otherwise it stops without overwriting."))
        }
        if !plan.uncommitted.isEmpty {
            note(t("WIP 區還有 \(plan.uncommitted.count) 個沒提交的改動，不會交回。WIP 區會保留，不會移到垃圾桶：",
                   "\(plan.uncommitted.count) uncommitted changes in the worktree are not handed back. The worktree is kept, not moved to the Trash:")
                 + "\n" + plan.uncommitted.prefix(8).joined(separator: "\n") + (plan.uncommitted.count > 8 ? "\n…" : ""))
        }

        if !plan.ignored.isEmpty {
            note(CommandRoomReplies.ignoredWorktreeNotice(plan.ignored, english: store.language == .english))
        }

        section(t("Commit", "Commits")) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(plan.commits, id: \.hash) { commit in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(commit.hash.prefix(8)).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text(commit.subject).font(.callout).lineLimit(1)
                        Spacer(minLength: 0)
                        if !commit.member.isEmpty { Text(commit.member).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        section(t("檔案", "Files")) {
            Text(plan.files.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                .lineLimit(12).frame(maxWidth: .infinity, alignment: .leading)
        }

        VStack(alignment: .leading, spacing: 8) {
            Toggle(t("推送到 origin", "Push to origin"), isOn: $push)
                .disabled(plan.remote == nil)
            Toggle(t("開 PR（用 gh）", "Open a pull request (with gh)"), isOn: $openPullRequest)
                .disabled(plan.remote == nil || !push || !plan.canOpenPullRequest)
            if plan.remote != nil && !plan.canOpenPullRequest {
                Text(t("找不到 gh 或 origin 不在 GitHub；推送後會附上開 PR 的連結。", "gh is missing or origin is not on GitHub; after pushing you get a link to open one."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(t("推送不會執行你 repo 的 git hook。", "Pushing does not run your repository's git hooks."))
                .font(.caption).foregroundStyle(.secondary)
        }
        if pullRequestOn(plan) {
            section(t("PR 標題與說明", "Pull request title and description")) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(t("標題", "Title"), text: $title).textFieldStyle(.roundedBorder)
                    TextEditor(text: $description)
                        .font(.callout.monospaced())
                        .frame(minHeight: 140)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(StudioWell(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityLabel(t("PR 說明", "Pull request description"))
                }
            }
        }
        Text(plan.uncommitted.isEmpty && plan.ignored.isEmpty
             ? t("交回後，WIP 區和這間指揮室的 git 資料會移到垃圾桶。", "Afterwards the worktree and this room's git data go to the Trash.")
             : t("交回後，WIP 區會留在目前的位置。", "Afterwards the worktree stays where it is."))
            .font(.caption).foregroundStyle(.secondary)
    }

    private func previewChanges(from previous: CommandDeliveryPlan, to current: CommandDeliveryPlan) -> String {
        var lines = [t("交回內容已更新，請查看後再次確認。", "Delivery details changed. Review them and confirm again.")]
        let previousHashes = Set(previous.commits.map(\.hash))
        let added = current.commits.filter { !previousHashes.contains($0.hash) }
        if !added.isEmpty {
            let summary = added.prefix(4).map { "\($0.hash.prefix(8)) \($0.subject)" }.joined(separator: "、")
            lines.append(t("新增 \(added.count) 個 commit（\(summary)）", "\(added.count) new commits (\(summary))"))
        } else if previous.commits != current.commits || previous.head != current.head {
            lines.append(t("分支上的 commit 已變更。", "The commits on the branch changed."))
        }
        if previous.pushDestinations != current.pushDestinations {
            lines.append(t("推送目的地已變更，請重新選擇是否推送。", "Push destinations changed. Choose again whether to push."))
        } else if previous.canOpenPullRequest != current.canOpenPullRequest {
            lines.append(t("開 PR 的可用狀態已變更。", "Pull request availability changed."))
        }
        if previous.uncommitted != current.uncommitted || previous.ignored != current.ignored {
            lines.append(t("WIP 區的本機檔案狀態已變更。", "Local files in the worktree changed."))
        }
        if previous.localBranchHead != current.localBranchHead {
            lines.append(t("本機 repo 裡的同名分支有變更。", "The branch of the same name in the local repository changed."))
        }
        return lines.joined(separator: "\n")
    }

    private func pullRequestOn(_ plan: CommandDeliveryPlan) -> Bool {
        plan.remote != nil && push && openPullRequest && plan.canOpenPullRequest
    }

    private func note(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusControl, style: .continuous))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func load() async {
        loadError = nil
        switch await store.deliveryPlan(room.id) {
        case .success(let found):
            plan = found
            push = found.remote != nil
            openPullRequest = found.remote != nil && found.canOpenPullRequest
            title = NamePresentation(language: store.language).commandRoom(room.title)
            description = store.pullRequestBody(room.id, plan: found)
        case .failure(let error):
            loadError = CommandRoomLabels(language: store.language, name: store.memberName).failure(error)
        }
    }

    private func deliver() {
        guard let plan else { return }
        working = true
        loadError = nil
        Task {
            let pushing = push && plan.remote != nil
            let result = await store.deliver(room.id, approved: plan, push: pushing,
                                           openPullRequest: pushing && openPullRequest && plan.canOpenPullRequest,
                                           title: title.trimmingCharacters(in: .whitespacesAndNewlines), body: description)
            working = false
            switch result {
            case .delivered:
                dismiss()
            case .previewChanged(let updated):
                previousPlan = plan
                if updated.pushDestinations != plan.pushDestinations { push = false }
                self.plan = updated
            case .failed(let error):
                loadError = error.displayText
            }
        }
    }
}

/// What delivery did, kept on top of the room once it is done.
struct CommandDeliveryBanner: View {
    let language: InterfaceLanguage
    let outcome: CommandDeliveryOutcome
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(t("分支 \(outcome.branch) 已交回（\(outcome.head.prefix(8))）", "\(outcome.branch) is handed back (\(outcome.head.prefix(8)))"),
                  systemImage: "arrow.uturn.backward.circle.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(StudioTheme.moss)
            HStack(spacing: 14) {
                if outcome.pushed { Text(t("已推送", "Pushed")) }
                if let link = outcome.pullRequestURL.flatMap(URL.init(string:)) {
                    Link(t("打開 PR", "Open the pull request"), destination: link)
                } else if let link = outcome.compareURL.flatMap(URL.init(string:)) {
                    Link(t("到 GitHub 開 PR", "Open a pull request on GitHub"), destination: link)
                }
                if outcome.retired { Text(t("WIP 區已移到垃圾桶", "The worktree is in the Trash")) }
            }
            .font(.caption).foregroundStyle(.secondary)
            ForEach(outcome.problems, id: \.self) { problem in
                Label(CommandLogPresentation(language: language).text(problem), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudioTheme.moss.opacity(0.1), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusControl, style: .continuous))
    }
}
