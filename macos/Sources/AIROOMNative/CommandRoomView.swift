import SwiftUI
import AppKit
import AIROOMCore
import AIROOMWording

/// 指揮室: rooms on the left; the selected room's conversation and task board on the right.
struct CommandRoomView: View {
    @ObservedObject var store: CommandRoomStore
    @Environment(\.colorScheme) private var scheme
    @State private var selectedID: UUID?
    @State private var creating = false
    @State private var confirmingRepository = false
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }

    private var rooms: [CommandRoom] { store.rooms.sorted { $0.updatedAt > $1.updatedAt } }
    private var selected: CommandRoom? { rooms.first { $0.id == selectedID } ?? rooms.first }

    var body: some View {
        HStack(spacing: 0) {
            roomList
                .frame(width: 250)
                .background(StudioTheme.surface(scheme).opacity(0.6))
            Divider()
            // .id: each room gets fresh view state (its draft, expanded cards).
            if let room = selected {
                CommandRoomDetail(store: store, room: room).id(room.id)
            } else {
                StudioEmptyState(icon: "person.3.sequence",
                                 title: t("交給指揮官", "Hand it to a commander"),
                                 detail: t("選一個專案資料夾、一位指揮官和幾位成員，寫下目標。指揮官會自己派工，有風險的動作才會停下來問你。",
                                           "Pick a project folder, a commander and a few members, and write the goal. The commander hands out the work and stops to ask you only before risky actions."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $creating) {
            NewCommandRoomSheet(store: store) { id in selectedID = id }
        }
        .onChange(of: store.pendingRepository, initial: true) { _, pending in
            confirmingRepository = pending != nil
        }
        .alert(t("這個資料夾還不是 git repo", "This folder is not a git repository yet"),
               isPresented: $confirmingRepository, presenting: store.pendingRepository.flatMap(store.room)) { room in
            Button(t("初始化並開始", "Initialise and start")) { store.initializeRepository(room.id) }
            Button(t("取消", "Cancel"), role: .cancel) { store.cancelRepositoryInitialization() }
        } message: { room in
            Text(t("AI Room 會在「\(room.folder)」執行 git init，把機密檔寫進 .git/info/exclude（不改 .gitignore），再用其他檔案建立第一筆 commit。機密檔不會進入歷史，資料夾裡的檔案也不會被改動。",
                   "AI Room will run git init in \(room.folder), list sensitive files in .git/info/exclude (not .gitignore), and make a first commit of the other files. Sensitive files never enter history, and no file in the folder is changed."))
        }
    }

    private var roomList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(t("指揮室", "Command Rooms")).font(.title3.bold())
                Spacer()
                Button { creating = true } label: { Label(t("新增指揮室", "New room"), systemImage: "plus") }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rooms) { room in
                        Button { selectedID = room.id } label: { roomRow(room) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
    }

    private func roomRow(_ room: CommandRoom) -> some View {
        let labels = store.labels
        let pending = room.pendingApprovals.count
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(NamePresentation(language: store.language).commandRoom(room.title)).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if pending > 0 {
                    // A count, and a word for VoiceOver: never colour alone.
                    Text("\(pending)").font(.caption2.weight(.bold)).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(StudioTheme.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(StudioTheme.orange)
                        .accessibilityLabel(t("\(pending) 張核准卡", "\(pending) approvals waiting"))
                }
            }
            HStack(spacing: 5) {
                Circle().fill(labels.tint(room.status)).frame(width: 6, height: 6)
                Text("\(labels.status(room)) · \((room.folder as NSString).lastPathComponent)")
                    .lineLimit(1)
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        .background(room.id == selected?.id ? StudioTheme.amber.opacity(0.14) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(room.id == selected?.id ? .isSelected : [])
    }
}

// MARK: New room

struct NewCommandRoomSheet: View {
    @ObservedObject var store: CommandRoomStore
    var onCreated: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var folder = ""
    @State private var commander: MemberID = .claude
    @State private var members: Set<MemberID> = []
    @State private var budget = 30
    @State private var goal = ""
    @State private var creationError: String?
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }

    private var commanders: [MemberID] { store.enabledMemberIDs.filter(store.canCommand) }
    private var withoutTools: [MemberID] { store.enabledMemberIDs.filter { members.contains($0) && !store.usesTools($0) } }
    private var ready: Bool {
        !folder.isEmpty && !members.isEmpty && commanders.contains(commander)
            && !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("新增指揮室", "New command room")).font(.title3.bold())
            // A plain two-column grid, not a grouped Form: there the goal editor became a
            // narrow, right-aligned box on the trailing side (seen in the installed app).
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    label(t("專案資料夾", "Project folder"))
                    HStack {
                        TextField("", text: $folder, prompt: Text(verbatim: "~/Projects/…")).textFieldStyle(.roundedBorder)
                        Button(t("選取…", "Choose…"), action: chooseFolder)
                    }
                }
                GridRow {
                    label(t("名稱", "Name"))
                    TextField("", text: $title, prompt: Text(t("可留空，預設「指揮室」", "Optional"))).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    label(t("指揮官", "Commander"))
                    Picker("", selection: $commander) {
                        ForEach(commanders) { member in Text(commanderTitle(member)).tag(member) }
                    }
                    .labelsHidden().fixedSize()
                }
                GridRow(alignment: .center) {
                    label(t("參加成員", "Members"))
                    MemberPicker(candidates: store.enabledMemberIDs, selection: $members)
                }
                GridRow {
                    label(t("預算", "Budget"))
                    HStack(spacing: 8) {
                        TextField("", value: $budget, format: .number).textFieldStyle(.roundedBorder).frame(width: 64)
                            .monospacedDigit()
                        Stepper("", value: $budget, in: 0...10_000, step: 5).labelsHidden()
                        Text(budget == 0 ? t("無上限", "No limit") : t("次呼叫（0 = 無上限）", "calls (0 = no limit)"))
                            .foregroundStyle(.secondary)
                    }
                }
                GridRow(alignment: .top) {
                    label(t("目標", "Goal")).padding(.top, 6)
                    TextEditor(text: $goal)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .background(StudioWell(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityLabel(t("目標", "Goal"))
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(t("成員在專案裡的 .airoom-wip 區、自己的分支上改檔，從最後一次 commit 開始；你還沒提交的改動不會帶進去。刪檔、大量刪改、敏感檔和預算用完都會停下來等你核准。",
                       "Members edit in the project's .airoom-wip area, on the room's own branch, starting from the last commit; your uncommitted changes are not included. Deleting files, large removals, sensitive files and a used-up budget all wait for your approval."))
                if !withoutTools.isEmpty {
                    Text(t("\(withoutTools.map(store.memberName).joined(separator: "、")) 的執行程式不能掛 AI Room 的工具：指揮官派工給他們時要列出檔案，由 AI Room 代為加鎖與提交。",
                           "\(withoutTools.map(store.memberName).joined(separator: ", ")) cannot load AI Room's tools: the commander lists the files when it hands them work, and AI Room claims and commits them."))
                }
                if let error = creationError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(t("建立並開始", "Create and start"), action: create)
                    .buttonStyle(.studioPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready)
            }
        }
        .padding(20).frame(width: 640)
        .onAppear {
            if !commanders.contains(commander), let first = commanders.first { commander = first }
            if members.isEmpty { members = Set(store.enabledMemberIDs.prefix(3)) }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).gridColumnAlignment(.trailing).foregroundStyle(.secondary)
    }

    /// "GPT · Codex"; just "Claude" when the member is named after its program.
    private func commanderTitle(_ member: MemberID) -> String {
        let name = store.memberName(member), program = store.executor(of: member).shortName
        return name == program ? name : "\(name) · \(program)"
    }

    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false; picker.canChooseDirectories = true; picker.allowsMultipleSelection = false
        if picker.runModal() == .OK, let url = picker.url { folder = url.path }
    }

    private func create() {
        let ordered = store.enabledMemberIDs.filter(members.contains)
        guard let id = store.create(title: title, goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
                              folder: (folder as NSString).expandingTildeInPath, commander: commander,
                              members: ordered, budgetLimit: max(0, budget)) else {
            creationError = store.lastError
            return
        }
        onCreated(id)
        dismiss()
        Task { await store.start(id) }
    }
}
