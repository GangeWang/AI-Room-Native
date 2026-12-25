import SwiftUI
import UniformTypeIdentifiers
import AIROOMCore
import AIROOMWording
import AIROOMIdentity

/// 圓桌: topics on the left; the selected topic's stage on the right.
struct RoundtableView: View {
    @ObservedObject var store: RoundtableStore
    @Environment(\.colorScheme) private var scheme
    @State private var composing = false
    @State private var confirmDelete: UUID?
    private var lang: InterfaceLanguage { store.language }
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, lang) }

    private var selected: RoundtableTopic? {
        store.topics.first { $0.id == store.selectedRoundtableID } ?? store.topics.first
    }

    var body: some View {
        HStack(spacing: 0) {
            topicList.frame(width: 250)
            Divider()
            Group {
                if let topic = selected { RoundtableTopicView(store: store, topic: topic) }
                else {
                    StudioEmptyState(icon: "person.3", title: t("還沒有議題", "No topics yet"),
                                     detail: t("開一個新議題：評審、比稿或方案比較。", "Open a topic: review, candidates or proposals."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $composing) { NewRoundtableSheet(store: store) }
        .confirmationDialog(t("刪除這個議題和它的審議紀錄？", "Delete this topic and its deliberation?"),
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button(t("刪除議題", "Delete topic"), role: .destructive) { if let id = confirmDelete { store.deleteRoundtable(id) } }
        }
    }

    private var topicList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(t("圓桌", "Roundtable")).font(.title3.bold())
                Spacer()
                Button { composing = true } label: { Label(t("開新議題", "New topic"), systemImage: "plus") }
                    .disabled(!store.canOpenTopic)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.topics) { topic in
                        Button { store.selectedRoundtableID = topic.id } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(topic.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(RoomPresentation(language: lang).roundtable(topic.kind).title).font(.caption2)
                                    Text("·").font(.caption2)
                                    Text(statusTitle(topic.status)).font(.caption2)
                                }.foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(topic.id == selected?.id ? StudioTheme.amber.opacity(0.14) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(t("刪除議題", "Delete topic"), role: .destructive) { confirmDelete = topic.id }
                        }
                    }
                    if !store.legacyTopics.isEmpty { legacy }
                }
            }
        }
        .padding(14)
        .background(StudioTheme.surface(scheme).opacity(0.6))
    }

    private var legacy: some View {
        DisclosureGroup(t("舊版圓桌紀錄", "Older roundtables")) {
            ForEach(store.legacyTopics.prefix(20)) { old in
                VStack(alignment: .leading, spacing: 4) {
                    Text(old.question).font(.caption.weight(.semibold)).lineLimit(2)
                    ForEach(old.results) { result in
                        Text(result.agent.shortName + t("：", ": ") + result.text).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                .padding(.vertical, 4)
                .textSelection(.enabled)
            }
        }
        .font(.caption).padding(.top, 10)
    }

    private func statusTitle(_ status: RoundtableStatus) -> String {
        switch status {
        case .preparing: return t("各自準備中", "Preparing")
        case .prepared: return t("待公開", "Ready to reveal")
        case .reviewing: return t("互評與整理問題", "Reviewing")
        case .discussing: return t("審議中", "Deliberating")
        case .conclusion: return t("等你確認結論", "Confirm conclusion")
        case .confirmed: return t("已確認", "Confirmed")
        }
    }
}

// MARK: One topic

struct RoundtableTopicView: View {
    @ObservedObject var store: RoundtableStore
    @Environment(\.colorScheme) private var scheme
    let topic: RoundtableTopic
    @State private var draft = ""
    @State private var comparing = false
    @State private var handoffProject: UUID?
    private var lang: InterfaceLanguage { store.language }
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, lang) }
    private var room: TeamRoom? { store.room(for: topic) }
    private var revealed: Bool { ![.preparing, .prepared].contains(topic.status) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                progress
                StudioPanel {
                    DisclosureGroup(t("材料／要求", "Material")) {
                        Text(topic.material).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                        if !topic.attachments.isEmpty {
                            Text(t("附件：", "Attachments: ") + topic.attachments.map(\.fileName).joined(separator: "、"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !topic.folder.isEmpty {
                            Text(t("工作資料夾（各自的副本）：", "Working folder (own copies): ") + topic.folder)
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            WithheldFilesNotice(folder: topic.folder)
                        }
                    }
                }
                stage
            }
            .padding(22)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $comparing) { CompareSheet(store: store, topic: topic) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ROUNDTABLE · \(RoomPresentation(language: lang).roundtable(topic.kind).title)").font(.caption.weight(.bold)).tracking(1.4).foregroundStyle(StudioTheme.warning)
            Text(topic.title).font(.title2.bold())
            HStack(spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    Text(step.0).font(.caption)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(step.1 ? StudioTheme.amber.opacity(0.25) : .secondary.opacity(0.1), in: Capsule())
                    if index < steps.count - 1 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private var steps: [(String, Bool)] {
        let order: [RoundtableStatus] = [.preparing, .prepared, .reviewing, .discussing, .conclusion, .confirmed]
        let at = order.firstIndex(of: topic.status) ?? 0
        return [(t("各自準備", "Prepare"), at >= 0), (t("公開", "Reveal"), at >= 2), (t("審議", "Deliberate"), at >= 3),
                (t("結論", "Conclude"), at >= 4), (t("確認", "Confirm"), at >= 5)]
    }

    private var progress: some View {
        HStack(spacing: 14) {
            ForEach(topic.members, id: \.self) { agent in
                HStack(spacing: 5) {
                    StudioAvatar(agent: agent, size: 22, running: store.roundtableRunning)
                    if let submission = topic.submission(agent) {
                        Image(systemName: submission.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(submission.succeeded ? .green : .orange)
                    } else {
                        Image(systemName: "circle.dotted").foregroundStyle(.secondary)
                    }
                    if agent == topic.lead {
                        Text(t("匯總", "Lead")).font(.caption2).padding(.horizontal, 5)
                            .background(.secondary.opacity(0.15), in: Capsule())
                    }
                }
            }
            Spacer()
            Text(t("已交 \(topic.completed)/\(topic.members.count) · 問題 \(topic.findingCount) 個 · 呼叫 \(topic.calls) 次",
                   "\(topic.completed)/\(topic.members.count) in · \(topic.findingCount) issues · \(topic.calls) calls"))
                .font(.caption).foregroundStyle(.secondary)
            if store.roundtableRunning {
                ProgressView().controlSize(.small)
                Button(t("停止", "Stop"), role: .destructive) { store.stopRoundtable() }
            }
        }
    }

    @ViewBuilder private var stage: some View {
        switch topic.status {
        case .preparing:
            StudioNotice(icon: "eye.slash", message: store.roundtableRunning
                ? t("成員正在各自準備，公開前互相看不到。", "Members are preparing independently; nobody sees the others yet.")
                : t("準備被中斷了，可以繼續讓還沒交的成員準備。", "Preparation stopped; continue with members who haven't submitted."))
            if !store.roundtableRunning {
                Button(t("繼續準備", "Continue preparing")) { store.prepareRoundtable(topic.id) }
                    .disabled(!store.storageAvailable)
            }
        case .prepared:
            StudioPanel {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(topic.pendingPreparations.isEmpty
                             ? t("大家都交了", "Everyone has submitted")
                             : t("已有成員交稿", "Some members have submitted")).font(.headline)
                        Text(topic.peerReview
                             ? t("公開後每位成員只看別人的版本互評，再由匯總成員整理問題清單。", "After reveal, each member reviews the others' versions; then the lead compiles an issue list.")
                             : t("公開後由匯總成員整理問題清單，接著開始審議。", "After reveal, the lead compiles an issue list, then deliberation starts."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !topic.pendingPreparations.isEmpty {
                        Button(t("繼續準備", "Continue preparing")) { store.prepareRoundtable(topic.id) }
                            .disabled(!store.storageAvailable || store.roundtableRunning)
                    }
                    Button(t("公開", "Reveal")) { store.revealRoundtable(topic.id) }
                        .buttonStyle(.studioPrimary).disabled(!store.storageAvailable || store.roundtableRunning || topic.completed == 0)
                }
            }
        default:
            revealedContent
        }
    }

    @ViewBuilder private var revealedContent: some View {
        StudioPanel {
            VStack(alignment: .leading, spacing: 8) {
                DisclosureGroup(t("各成員的版本", "Versions")) {
                    ForEach(topic.submissions) { submission in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                StudioAvatar(agent: submission.agent, size: 20)
                                Text(store.memberName(submission.agent)).font(.subheadline.weight(.semibold))
                                if topic.adopted == submission.agent {
                                    Label(t("已採用", "Adopted"), systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
                                }
                            }
                            RichText(submission.succeeded ? submission.text : t("沒有完成：", "Not completed: ") + RoomPresentation(language: lang).failure(submission.error ?? ""), font: .callout)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 6)
                    }
                }
                if !topic.peerReviews.isEmpty {
                    DisclosureGroup(t("互評", "Peer reviews")) {
                        ForEach(topic.peerReviews) { review in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(store.memberName(review.agent)).font(.subheadline.weight(.semibold))
                                RichText(review.succeeded ? review.text : RoomPresentation(language: lang).failure(review.error ?? ""), font: .callout).textSelection(.enabled)
                            }.padding(.vertical, 6)
                        }
                    }
                }
                DisclosureGroup(t("問題清單（\(topic.findingCount) 個）", "Issue list (\(topic.findingCount))")) {
                    if let error = topic.findingsError {
                        HStack {
                            Label(t("問題清單沒有整理完成：", "Issue list failed: ") + RoomPresentation(language: lang).failure(error), systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange)
                            Spacer()
                            Button(t("重新整理問題清單", "Compile again")) { store.recompileFindings(topic.id) }
                                .disabled(!store.storageAvailable || topic.status == .reviewing || store.roundtableRunning || store.roomRunning)
                        }
                    } else {
                        RichText(topic.findings.isEmpty ? t("整理中……", "Compiling…") : topic.findings, font: .callout)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        if topic.status == .reviewing {
            if store.roundtableRunning {
                StudioNotice(icon: "hourglass", message: t("正在互評並整理問題清單，完成後會自動開始審議。", "Reviewing and compiling issues; deliberation starts automatically."))
            } else {
                HStack {
                    Button(t("繼續互評與整理", "Continue review and compilation")) { store.revealRoundtable(topic.id) }
                    if !topic.pendingPeerReviews.isEmpty {
                        Button(t("略過未完成的互評", "Skip unfinished reviews")) {
                            store.revealRoundtable(topic.id, skipPendingReviews: true)
                        }
                    }
                }
                .disabled(!store.storageAvailable)
            }
        }
        if let room { deliberation(room) }
        conclusionPanel
    }

    private func deliberation(_ room: TeamRoom) -> some View {
        StudioPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(t("審議討論", "Deliberation"), systemImage: "bubble.left.and.bubble.right").font(.headline)
                    Spacer()
                    if topic.kind.hasCandidates {
                        Button(t("下一步：比較並選擇候選", "Next: compare candidates")) { comparing = true }
                    }
                    if [.discussing].contains(topic.status) && !store.roomRunning {
                        // The lead (匯總成員) writes the minutes by default; others via the arrow.
                        Menu {
                            ForEach(topic.members, id: \.self) { agent in
                                Button(t("請 \(store.memberName(agent)) 整理", "Ask \(store.memberName(agent))")) {
                                    store.concludeRoundtable(topic.id, by: agent)
                                }
                            }
                        } label: {
                            Text(t("整理會議紀要", "Write minutes"))
                        } primaryAction: { store.concludeRoundtable(topic.id, by: topic.lead) }
                        .disabled(!store.storageAvailable)
                        .buttonStyle(.automatic)
                        .fixedSize()
                        .help(t("由匯總成員 \(store.memberName(topic.lead)) 整理；按箭頭可改請其他成員", "Written by the lead, \(store.memberName(topic.lead)); use the arrow to pick someone else"))
                    }
                }
                ForEach(room.entries.filter { $0.speaker != .system }) { entry in
                    HStack(alignment: .top, spacing: 8) {
                        if let agent = entry.agent { StudioAvatar(agent: agent, size: 24) }
                        else { Image(systemName: "person.crop.circle.fill").font(.title3).foregroundStyle(StudioTheme.warning) }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(entry.displayedSpeaker(language: lang)).font(.caption.weight(.semibold))
                                if entry.isMinutes { Label(t("會議紀要", "Minutes"), systemImage: "doc.text").font(.caption2).foregroundStyle(StudioTheme.amber) }
                                if entry.delivery == .inProgress { ProgressView().controlSize(.mini) }
                            }
                            RichText(entry.isReaction ? t("回應了 ", "reacted ") + entry.body : entry.displayedBody(language: lang), font: .callout)
                                .textSelection(.enabled)
                        }
                    }
                }
                if room.lounge.phase == .paused && !store.roomRunning {
                    HStack {
                        Label(room.lounge.reason.map(SystemNotePresentation(language: lang).waitingReason) ?? t("審議已暫停", "Paused"), systemImage: "pause.circle")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(t("繼續", "Continue")) { store.resumeDeliberation(in: room.id) }.controlSize(.small)
                            .disabled(!store.storageAvailable)
                    }
                }
                if room.lounge.phase == .awaitingHost {
                    HStack {
                        Text(t("有人舉手：", "Hands up: ")).font(.caption)
                        ForEach(topic.members.filter { (room.lounge.hands[$0.rawValue]?.want ?? 0) > 0 && !room.lounge.supplemented.contains($0) }, id: \.self) { agent in
                            Button(t("請 \(store.memberName(agent)) 補充", "Let \(store.memberName(agent)) add")) { store.pickHand(agent, in: room.id) }
                        }
                        Button(t("不用了", "No one")) { store.pickHand(nil, in: room.id) }
                    }.controlSize(.small).disabled(!store.storageAvailable)
                }
                if topic.status == .discussing {
                    HStack {
                        TextField(t("在審議中發言（每位成員會回答一次）", "Speak in the deliberation (each member answers once)"), text: $draft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(send)
                        if store.roomRunning {
                            Button(t("停止", "Stop"), role: .destructive) { store.stopDeliberation() }
                        }
                        Button(t("送出", "Send"), action: send)
                            .disabled(!store.storageAvailable || store.roomRunning || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func send() {
        if store.sendToDeliberation(topic.id, text: draft) { draft = "" }
    }

    @ViewBuilder private var conclusionPanel: some View {
        if topic.status == .conclusion || topic.status == .confirmed {
            StudioPanel {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(t("結論", "Conclusion"), systemImage: "checkmark.seal").font(.headline)
                        Spacer()
                        if topic.status == .conclusion {
                            Button(t("確認結論", "Confirm conclusion")) { store.confirmConclusion(topic.id) }
                                .buttonStyle(.studioPrimary)
                        } else {
                            Label(t("已確認", "Confirmed"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                    if let adopted = topic.adopted {
                        Text(t("採用：\(store.memberName(adopted)) 的版本", "Adopted: \(store.memberName(adopted))'s version")).font(.caption)
                    }
                    RichText(topic.conclusion, font: .callout).textSelection(.enabled)
                    if topic.status == .confirmed { handoff }
                }
            }
        }
    }

    @ViewBuilder private var handoff: some View {
        let flows = store.handoffProjects
        if let projectID = topic.handoffProjectID {
            Text(t("已帶回專案：", "Handed to project: ") + store.projectTitle(projectID))
                .font(.caption).foregroundStyle(.secondary)
        } else if !flows.isEmpty {
            HStack {
                Picker(t("帶回專案", "Hand to project"), selection: $handoffProject) {
                    Text(t("選擇專案", "Choose project")).tag(UUID?.none)
                    ForEach(flows) { flow in Text(flow.title).tag(Optional(flow.id)) }
                }.frame(maxWidth: 320)
                Button(t("帶回專案", "Hand over")) { if let id = handoffProject { store.handoffTopicToFlow(topic.id, flowID: id) } }
                    .disabled(handoffProject == nil)
            }
            Text(t("結論會作為該專案下一次寫方案的材料，只用一次；不會自動寫檔或開工。", "The conclusion becomes material for that project's next plan, once; nothing runs automatically."))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: Side-by-side comparison

struct CompareSheet: View {
    @ObservedObject var store: RoundtableStore
    @Environment(\.dismiss) private var dismiss
    let topic: RoundtableTopic
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(t("並排比較", "Compare side by side")).font(.title3.bold())
                Spacer()
                Button(t("完成", "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(topic.submissions.filter(\.succeeded)) { submission in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            StudioAvatar(agent: submission.agent, size: 24)
                            Text(store.memberName(submission.agent)).font(.headline)
                            Spacer()
                            if store.topics.first(where: { $0.id == topic.id })?.adopted == submission.agent {
                                Label(t("已採用", "Adopted"), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                            } else {
                                Button(t("採用此候選", "Adopt this")) { store.adoptCandidate(topic.id, agent: submission.agent) }
                                    .buttonStyle(.studioPrimary)
                            }
                        }
                        ScrollView {
                            RichText(submission.text, font: .callout).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .background(StudioWell(), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(20)
        .frame(minWidth: 860, minHeight: 560)
    }
}

// MARK: New topic

struct NewRoundtableSheet: View {
    @ObservedObject var store: RoundtableStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var kind: RoundtableKind = .proposals
    @State private var material = ""
    @State private var pickedFiles: [PickedMaterial] = []
    @State private var problem: String?
    @State private var members = Set(MemberID.builtIn)
    @State private var lead: MemberID = .claude
    @State private var peerReview = true
    @State private var importing = false
    @State private var folder = ""
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }
    /// Every problem from one pick, one per line, so "too many" isn't hidden behind a file that failed to read.
    static func pickProblem(_ problems: [String]) -> String? {
        problems.isEmpty ? nil : problems.joined(separator: "\n")
    }
    /// Room for the most one pick can report (every file unreadable, plus "too many"); a longer
    /// save error is cut here and shown whole on hover, so the buttons below stay on screen.
    static let problemLineLimit = AttachmentPolicy.maxPerMessage + 1
    /// A folder the material names that exists and isn't picked yet, offered in one click.
    private var suggestedFolder: String? {
        guard folder.isEmpty else { return nil }
        return RoundtableFlow.mentionedFolders(in: material).first { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("開新議題", "New roundtable topic")).font(.title3.bold())
            Picker("", selection: $kind) {
                ForEach(RoundtableKind.allCases) { Text(RoomPresentation(language: store.language).roundtable($0).title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Text(RoomPresentation(language: store.language).roundtable(kind).detail).font(.caption).foregroundStyle(.secondary)
            TextField(t("議題名稱（可留空，自動取材料開頭）", "Title (optional)"), text: $title).textFieldStyle(.roundedBorder)
            TextEditor(text: $material).font(.body).frame(minHeight: 160)
                .overlay(alignment: .topLeading) {
                    if material.isEmpty {
                        Text(t("寫下材料或要求……", "Material or requirements…")).foregroundStyle(.secondary).padding(6).allowsHitTesting(false)
                    }
                }
                .border(.secondary.opacity(0.3))
            HStack {
                Button { importing = true } label: { Label(t("附加檔案", "Attach files"), systemImage: "paperclip") }
                    .disabled(!store.canOpenTopic || pickedFiles.count >= AttachmentPolicy.maxPerMessage)
                Text(pickedFiles.map(\.attachment.fileName).joined(separator: "、")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !pickedFiles.isEmpty {
                    Button(t("清除附件", "Clear files")) { pickedFiles.removeAll(); problem = nil }
                }
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red).lineLimit(Self.problemLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).help(problem)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    TextField(t("工作資料夾（可留空）", "Working folder (optional)"), text: $folder).textFieldStyle(.roundedBorder)
                    Button(t("選取…", "Choose…")) {
                        let picker = NSOpenPanel()
                        picker.canChooseFiles = false; picker.canChooseDirectories = true; picker.allowsMultipleSelection = false
                        if picker.runModal() == .OK, let url = picker.url { folder = url.path }
                    }
                }
                if let suggestedFolder {
                    Button { folder = suggestedFolder } label: {
                        Label(t("用材料裡提到的資料夾：", "Use the folder in the material: ") + suggestedFolder, systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.link).font(.caption)
                }
                Text(folder.isEmpty
                     ? t("沒選資料夾：成員只看得到上面的文字和附件，不能用工具。",
                         "No folder: members see only the text and attachments, with no tools.")
                     : t("每位成員各拿一份副本（濾掉機密檔、.git 和建置產物），可以讀檔、執行指令、建置、跑測試；改動不會回到原資料夾。",
                         "Each member gets its own copy (no secrets, .git or build output) and may read, run commands, build and test; nothing is written back."))
                    .font(.caption).foregroundStyle(.secondary)
                WithheldFilesNotice(folder: folder)
            }
            HStack(alignment: .center, spacing: 14) {
                Text(t("參加成員", "Members")).font(.subheadline).fixedSize()
                MemberPicker(candidates: store.enabledMemberIDs, selection: $members)
                Spacer(minLength: 0)
                Picker(t("匯總成員", "Lead"), selection: $lead) {
                    ForEach(store.memberIDs.filter(members.contains)) { Text(store.memberName($0)).tag($0) }
                }.fixedSize()
            }
            Toggle(t("公開後互評（每人只看別人的版本並提意見）", "Peer review after reveal (each sees only the others)"), isOn: $peerReview)
                .toggleStyle(.checkbox)
            HStack {
                Text(t("成員會各自獨立準備，公開前互相看不到。每一步都會呼叫 AI。", "Members prepare independently and can't see each other until reveal. Each step calls the AI."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(t("取消", "Cancel")) { dismiss() }
                Button(t("開始準備", "Start")) {
                    if store.openRoundtable(title: title, kind: kind, material: material, attachments: [],
                                            folder: folder, members: Array(members), lead: lead, peerReview: peerReview,
                                            pickedFiles: pickedFiles) {
                        dismiss()
                    } else {
                        problem = store.statusMessage
                    }
                }
                .buttonStyle(.studioPrimary)
                .disabled(!store.canOpenTopic || members.count < 2 ||
                          (material.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pickedFiles.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 680)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .pdf, .text, .sourceCode, .json, .data],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                let selection = store.pickMaterial(urls, existingCount: pickedFiles.count)
                pickedFiles += selection.files
                problem = Self.pickProblem(selection.problems)
            case .failure(let error):
                problem = RoomPresentation(language: store.language).failure(error)
            }
        }
    }
}
