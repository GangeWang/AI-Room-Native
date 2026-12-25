import SwiftUI
import AIROOMCore
import AIROOMWording

struct StudioDashboard: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @EnvironmentObject private var activity: AgentActivity
    @EnvironmentObject private var accountStore: ServiceStore<OfficialCLIAccountChecks>
    private var attention = AttentionSource()
    @Environment(\.colorScheme) private var scheme
    let onChat: (MemberID) -> Void
    let onProject: () -> Void
    let onRoom: () -> Void
    let onMembers: () -> Void
    let onMemberCard: (MemberID) -> Void
    let onSettings: () -> Void

    init(onChat: @escaping (MemberID) -> Void, onProject: @escaping () -> Void,
         onRoom: @escaping () -> Void, onMembers: @escaping () -> Void,
         onMemberCard: @escaping (MemberID) -> Void, onSettings: @escaping () -> Void = {}) {
        self.onChat = onChat
        self.onProject = onProject
        self.onRoom = onRoom
        self.onMembers = onMembers
        self.onMemberCard = onMemberCard
        self.onSettings = onSettings
    }

    private var lang: InterfaceLanguage { archiveStore.archive.settings.language }
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, lang) }

    var body: some View {
        let projects = DashboardProjects(archiveStore.archive)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                hero(projectCount: projects.count)

                // Wraps into rows on a narrow window instead of squeezing each card to a sliver.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 172, maximum: 260), spacing: 15, alignment: .top)],
                          alignment: .leading, spacing: 15) {
                    ForEach(archiveStore.visibleAgents) { agent in
                        let card = archiveStore.archive.members.first(where: { $0.agent == agent })
                        StudioHoverReader { hovering in
                        VStack(alignment: .leading, spacing: 0) {
                            // Card face in relief: cut-out figure over its own pressed silhouette.
                            // The face opens the member card; under the pointer the figure lifts off the stock.
                            Button { onMemberCard(agent) } label: {
                                StudioReliefPortrait(agent: agent, lifted: hovering)
                                    .frame(height: 232)
                                    .clipped()
                                    // Clipping only hides overflow; this also keeps it from taking clicks.
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.studioPressable)
                            .accessibilityLabel(t("\(card?.name ?? agent.shortName) 的人物卡", "\(card?.name ?? agent.shortName)'s card"))
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(StudioTheme.hairline(scheme)).frame(height: 1)
                            }
                            VStack(alignment: .leading, spacing: 9) {
                                HStack(spacing: 8) {
                                    Circle().fill(activity.busyAgents.contains(agent) ? StudioTheme.orange : StudioTheme.moss)
                                        .frame(width: 8, height: 8)
                                    Text(card?.name ?? agent.shortName).font(.system(.title3, design: .rounded).weight(.semibold))
                                        .lineLimit(1).minimumScaleFactor(0.85)
                                        .layoutPriority(1)
                                    Spacer(minLength: 4)
                                    // The name wins the space: on a narrow card the label shrinks to its mark.
                                    ViewThatFits(in: .horizontal) {
                                        HStack(spacing: 4) {
                                            ExecutorLogo(executor: agent.executor, size: 13)
                                            Text(agent.executor.rawValue).lineLimit(1).fixedSize()
                                        }
                                        .padding(.leading, 3).padding(.trailing, 6)
                                        ExecutorLogo(executor: agent.executor, size: 13).padding(.horizontal, 3)
                                    }
                                        .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                        .padding(.vertical, 2)
                                        .help(agent.executor.rawValue)
                                        .background(StudioTheme.subtleFill(scheme), in: Capsule())
                                }
                                Text(activity.busyAgents.contains(agent)
                                     ? t("正在工作", "Working")
                                     : (card?.enabled == false ? t("尚未啟用", "Disabled") : t("準備就緒時可以接收訊息", "Available for new tasks")))
                                    .font(.caption).foregroundStyle(.secondary)
                                if let motto = card?.motto, !motto.isEmpty {
                                    Text(NamePresentation(language: archiveStore.archive.settings.language).quoted(motto: motto)).font(.caption).italic().foregroundStyle(.secondary).lineLimit(2)
                                }
                                HStack {
                                    Button(t("人物卡", "Profile")) { onMemberCard(agent) }
                                    Spacer(minLength: 6)
                                    Button { onChat(agent) } label: {
                                        Label(t("前往工位", "Open desk"), systemImage: "arrow.right")
                                    }
                                    .buttonStyle(.studioPrimary)
                                    .disabled(card?.enabled == false)
                                }
                                .controlSize(.small)
                            }
                            .padding(16)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.radiusPanel, style: .continuous))
                        .studioCard(radius: StudioMetrics.radiusPanel)
                        .studioBevel(radius: StudioMetrics.radiusPanel)
                        .overlay(RoundedRectangle(cornerRadius: StudioMetrics.radiusPanel, style: .continuous)
                            .strokeBorder(agent.studioColor.opacity(hovering ? 0.7 : 0), lineWidth: 1.5)
                            .allowsHitTesting(false))
                        .frame(maxWidth: .infinity)
                        }
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) { preflightPanel; projectPanel(projects) }
                    VStack(alignment: .leading, spacing: 16) { preflightPanel; projectPanel(projects) }
                }
                Text(t("所有工作台紀錄保存在本機。外部 AI CLI 可能需要連接其官方服務。", "Workbench history stays on this device. External AI CLIs may connect to their official services."))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(StudioMetrics.page)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
    }

    private var greeting: String {
        let name = archiveStore.archive.settings.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let hour = Calendar.current.component(.hour, from: Date())
        let word: String
        switch hour {
        case 5..<11: word = t("早安", "Good morning")
        case 11..<17: word = t("午安", "Good afternoon")
        case 17..<22: word = t("晚上好", "Good evening")
        default: word = t("夜深了", "Late night")
        }
        return name.isEmpty ? word : word + t("，", ", ") + name
    }

    /// A banner lit by the same time-of-day artwork as the lounge, with the studio's pulse below it.
    private func hero(projectCount: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return VStack(alignment: .leading, spacing: 14) {
            Text(greeting).font(.headline).foregroundStyle(.secondary)
            Text(t("歡迎來到 AIROOM。", "Welcome to AIROOM."))
                .font(StudioType.heroTitle)
                .foregroundStyle(StudioTheme.ink(scheme))
            Text(t("讓你的 AI 成員一起討論、獨立比較提案，或在你確認後將修改寫入專案。", "Talk with your AI teammates, compare independent ideas, and approve project changes before writeback."))
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .lineSpacing(2)
                .frame(maxWidth: 560, alignment: .leading)
            HStack(spacing: 10) {
                Button(action: onProject) {
                    Label(t("打開專案工作區", "Open Projects"), systemImage: "folder.badge.plus")
                }.buttonStyle(.studioPrimary)
                Button(action: onRoom) { Label(t("前往茶歇室", "Visit Lounge"), systemImage: "cup.and.saucer") }
                Button(action: onMembers) { Label(t("管理人物卡", "Manage Members"), systemImage: "person.crop.rectangle.stack") }
            }
            .padding(.top, 2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { statChips(projectCount: projectCount) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8, alignment: .leading)],
                          alignment: .leading, spacing: 8) { statChips(projectCount: projectCount) }
            }
            .padding(.top, 6)
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            TimelineView(.periodic(from: .now, by: 300)) { context in
                ZStack {
                    StudioTheme.surface(scheme)
                    Color.clear
                        .overlay {
                            if let art = StudioAsset.image(StudioAsset.backdrop(for: context.date)) {
                                Image(nsImage: art).resizable().scaledToFill()
                                    .opacity(scheme == .dark ? 0.55 : 0.7)
                            }
                        }
                        .clipped()
                    // Paper fades in from the left so the copy always sits on a calm field.
                    LinearGradient(stops: [
                        .init(color: StudioTheme.surface(scheme), location: 0),
                        .init(color: StudioTheme.surface(scheme).opacity(0.92), location: 0.42),
                        .init(color: StudioTheme.surface(scheme).opacity(0.35), location: 0.78),
                        .init(color: StudioTheme.surface(scheme).opacity(0.15), location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(StudioTheme.border(scheme), lineWidth: 1))
    }

    @ViewBuilder private func statChips(projectCount: Int) -> some View {
        statChip(value: archiveStore.visibleAgents.count, label: t("位成員", "members"), icon: "person.2.fill", tint: StudioTheme.plum)
        statChip(value: activity.busyAgents.count, label: t("正在工作", "working"), icon: "bolt.fill", tint: StudioTheme.orange)
        statChip(value: attention.snapshot.visible.count, label: t("待你處理", "need you"), icon: "checklist", tint: StudioTheme.rose)
        statChip(value: projectCount, label: t("個專案", projectCount == 1 ? "project" : "projects"),
                 icon: "folder.fill", tint: StudioTheme.sky)
    }

    private func statChip(value: Int, label: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(tint)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text("\(value)").font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                // Counts roll to their new value instead of jumping.
                .contentTransition(.numericText(value: Double(value)))
                .animation(StudioMotion.settle, value: value)
                .foregroundStyle(StudioTheme.ink(scheme))
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(StudioTheme.border(scheme).opacity(0.7), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private var preflightPanel: some View {
                    StudioPanel {
                        VStack(alignment: .leading, spacing: 12) {
                            StudioSectionTitle(t("開工前檢查", "Preflight Checklist"), icon: "checklist")
                            ForEach(archiveStore.memberIDs) { agent in preflightRow(agent) }
                            StudioNotice(message: t("「去登入」會在終端機打開官方程式自己的登入流程；AIROOM 不接觸帳號密碼或 Token。", "\"Sign in\" opens the official CLI's own login in Terminal; AIROOM never handles passwords or tokens."))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
    }

    private func projectPanel(_ projects: DashboardProjects) -> some View {
        StudioPanel {
            VStack(alignment: .leading, spacing: 13) {
                StudioSectionTitle(t("專案進度", "Project Activity"), icon: "square.stack.3d.up")
                if projects.count == 0 {
                    Text(t("還沒有專案。可以先新增一個資料夾。", "No projects yet. Add a project folder to begin."))
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(projects.flows) { flow in
                        projectRow(title: flow.title, folder: flow.folder) {
                            StudioStatusBadge(text: DashboardProjects.status(for: flow, language: lang),
                                              tint: flow.step == .completed ? StudioTheme.moss : StudioTheme.orange)
                        }
                    }
                    ForEach(projects.legacy) { project in
                        projectRow(title: project.title, folder: project.originalFolder) {
                            StudioPhasePill(phase: project.phase, language: lang)
                        }
                    }
                }
                Button(t("查看專案", "View Projects"), action: onProject)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func projectRow<Status: View>(title: String, folder: String, @ViewBuilder status: () -> Status) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(2).help(title)
                Text(folder).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(folder)
            }
            Spacer(minLength: 4)
            status().fixedSize()
        }
    }
}

struct StudioMemberSheet: View {
    @EnvironmentObject private var archiveStore: ArchiveStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    let agent: MemberID
    let onDesk: () -> Void
    let onManage: () -> Void
    private func t(_ zh: String, _ en: String) -> String {
        StudioI18n.t(zh, en, archiveStore.archive.settings.language)
    }
    var body: some View {
        let member = archiveStore.archive.members.first(where: { $0.agent == agent })
        VStack(spacing: 0) {
            StudioReliefPortrait(agent: agent)
                .frame(height: 230).clipped()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(member?.name ?? agent.shortName).font(.title2.bold())
                    Spacer()
                    Text(agent.executor.rawValue).foregroundStyle(.secondary)
                }
                Text(member?.persona.isEmpty == false ? (member?.persona ?? "") : t("這張人物卡尚未設定個性與分工。", "No persona or role has been configured."))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Button(t("編輯人物卡", "Edit Profile"), action: onManage)
                    Spacer()
                    Button(t("前往成員工位", "Open Member Desk"), action: onDesk)
                        .buttonStyle(.studioPrimary)
                }
            }
            .padding(20)
        }
        .background(StudioTheme.surface(scheme))
        // A way back out for a card opened by accident; Esc closes it too.
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 26, height: 26)
                    .background(.regularMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help(t("關閉", "Close"))
            .accessibilityLabel(t("關閉", "Close"))
            .padding(12)
        }
    }
}

extension StudioDashboard {
    @ViewBuilder func preflightRow(_ agent: MemberID) -> some View {
        let executor = archiveStore.executor(of: agent)
        let status = accountStore.service.statuses[executor]
        HStack(spacing: 8) {
            StudioAvatar(agent: agent, size: 27, running: activity.busyAgents.contains(agent))
            Text(archiveStore.memberName(agent)).font(.subheadline.weight(.medium))
            Spacer()
            switch status {
            case .authenticated:
                StudioStatusBadge(text: t("已就緒", "Ready"), tint: StudioTheme.moss, icon: "checkmark")
            case .unreadableSignIn:
                StudioStatusBadge(text: t("登入格式不支援", "Unsupported sign-in format"), tint: StudioTheme.orange)
                Button(t("查看設定", "View settings"), action: onSettings).controlSize(.small)
            case .notLoggedIn:
                StudioStatusBadge(text: t("需要登入", "Sign-in needed"), tint: StudioTheme.orange)
                Button(t("去登入", "Sign in")) { model.openOfficialLogin(for: executor) }.controlSize(.small)
                Button { model.checkVendorCLIAccount(for: executor) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help(t("重新檢查", "Check again"))
            case .unsupportedPlatform:
                StudioStatusBadge(text: t("此平台不支援", "Unsupported platform"), tint: StudioTheme.slate)
            case .missingExecutable:
                StudioStatusBadge(text: t("缺少程式", "CLI missing"), tint: .red)
                Button(t("設定路徑", "Set path"), action: onSettings).controlSize(.small)
            case .checking, nil:
                ProgressView().controlSize(.mini)
                Text(t("檢查中", "Checking")).font(.caption).foregroundStyle(.secondary)
            case .notConfirmed, .timedOut:
                StudioStatusBadge(text: t("無法確認", "Unconfirmed"), tint: StudioTheme.slate)
                Button { model.checkVendorCLIAccount(for: executor) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help(t("重新檢查", "Check again"))
            }
        }
    }
}

struct StudioAttentionView: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    private var attention = AttentionSource()
    let onOpen: (AttentionItem.Target) -> Void

    init(onOpen: @escaping (AttentionItem.Target) -> Void) {
        self.onOpen = onOpen
    }

    private func t(_ zh: String, _ en: String) -> String {
        StudioI18n.t(zh, en, archiveStore.archive.settings.language)
    }
    private func icon(_ kind: AttentionKind) -> String {
        switch kind {
        case .question: return "questionmark.bubble"
        case .decision: return "hand.raised"
        case .unknown: return "exclamationmark.triangle"
        case .login: return "person.crop.circle.badge.exclamationmark"
        case .missing: return "xmark.circle"
        case .acceptance: return "doc.text.magnifyingglass"
        }
    }
    var body: some View {
        let items = attention.snapshot.visible
        GeometryReader { page in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StudioPageHeading(title: t("待你處理", "Needs Attention"),
                    subtitle: t("成員在等你回答、需要你點名或登入、有結果要核對、有成品等你驗收，都會列在這裡。", "Questions for you, picks, sign-ins, results to check and work to accept."))
                if items.isEmpty {
                    // Nothing to list: the empty state takes the middle of the page and the
                    // notice the foot, instead of all three piling up in the top third.
                    Spacer(minLength: 24)
                    StudioEmptyState(icon: "checkmark.circle", title: t("目前沒有待辦", "All clear"),
                                     detail: t("需要你處理的事會出現在這裡。", "Anything that needs you will show up here."))
                    Spacer(minLength: 24)
                }
                ForEach(items) { item in
                    let words = AttentionPresentation(language: archiveStore.archive.settings.language).text(item.reason)
                    StudioPanel {
                        HStack(spacing: 14) {
                            Image(systemName: icon(item.kind)).font(.title2).foregroundStyle(StudioTheme.orange)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(words.title).font(.headline)
                                Text(words.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                            Spacer()
                            Button(t("忽略", "Ignore")) { model.ignoreAttention(item) }
                                .help(t("只隱藏這則提醒，原本的工作和狀態都保留；內容有變化時會再出現。",
                                        "Only hides this reminder; the work stays as it is. It comes back if it changes."))
                                .disabled(!archiveStore.storage.canEdit)
                            Button(t("前往", "Open")) { onOpen(item.target) }
                        }
                    }
                }
                if attention.snapshot.ignoredCount > 0 {
                    Button(t("重新顯示已忽略的 \(attention.snapshot.ignoredCount) 則", "Show \(attention.snapshot.ignoredCount) ignored")) {
                        model.showIgnoredAttention()
                    }
                    .buttonStyle(.borderless).font(.caption)
                    .disabled(!archiveStore.storage.canEdit)
                }
                StudioNotice(message: t("這個頁面只負責帶你過去；不會自動回答、批准寫回或重送任何請求。", "This page only takes you there; it never answers, approves writeback or resends anything."))
            }
            .padding(StudioMetrics.page)
            // At least the window's height, so the spacers above have room to share.
            .frame(minHeight: page.size.height, alignment: .top)
            .frame(maxWidth: 900).frame(maxWidth: .infinity)
        }
        }
    }
}
