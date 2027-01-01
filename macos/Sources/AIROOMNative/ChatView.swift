import SwiftUI
import UniformTypeIdentifiers
import AIROOMCore
import AIROOMWording

struct ChatView: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @EnvironmentObject private var catalogStore: ServiceStore<ModelCatalogLoader>
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let agent: MemberID
    @ObservedObject var store: DeskStore
    @ObservedObject var memberLife: MemberLifeStore
    @State private var composing = false
    @State private var importing = false
    @State private var renaming = false
    @State private var renameText = ""
    @State private var dropTargeted = false
    @State private var choosingFolder = false
    @State private var discardTopic: UUID?
    @State private var confirmManualRecovery = false
    @State private var manualRecovery: ManualRecovery?
    @State private var undoReview: DeskStore.InterruptedUndoReview?
    @State private var undoSelection: Set<String> = []

    private struct ManualRecovery {
        let topicID: UUID
        let notice: DeskWorkspace.RecoveryNotice
    }

    private var lang: InterfaceLanguage { store.language }
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, lang) }
    private var vendorButtonTitle: String {
        switch agent.executor {
        case .codex: return t("在 Codex App 開新工作階段", "New session in Codex App")
        case .claude: return t("在 Claude App 開新工作階段", "New session in Claude App")
        case .deepseek: return t("打開 DeepSeek Harness", "Open DeepSeek Harness")
        case .antigravity: return t("打開 Antigravity", "Open Antigravity")
        case .zcode: return t("打開 ZCode", "Open ZCode")
        case .unavailable: return t("執行器不支援", "Unsupported program")
        }
    }
    private var memberName: String { store.card(agent)?.name ?? agent.shortName }
    private var acceptsFiles: Bool { agent.executor.acceptsFiles }
    private var busy: Bool { store.isBusy(agent) }
    private var topic: Conversation? { store.activeTopic(for: agent) }
    private var draft: String { store.chatDrafts[agent] ?? "" }
    private var pendingAttachments: [ChatAttachment] { store.chatAttachments[agent] ?? [] }
    private var recoveryNotice: DeskWorkspace.RecoveryNotice? { topic.flatMap { store.deskRecoveryNotices[$0.id] } }
    private var canSend: Bool {
        agent.executor != .unavailable && !composing && !busy && recoveryNotice == nil && archiveStore.storage == .saved
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let member = store.card(agent), member.executor == .unavailable {
                StudioNotice(message: member.unavailableNotice(in: lang))
            }
            Rectangle().fill(StudioTheme.hairline(scheme)).frame(height: 1)
            transcript
            Rectangle().fill(StudioTheme.hairline(scheme)).frame(height: 1)
            composer
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .pdf, .text, .sourceCode, .json, .data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { store.addAttachments(urls, to: agent) }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { store.setTopicFolder(agent, to: url) }
        }
        .task(id: topic?.id) { if let id = topic?.id { store.refreshDesk(id) } }
        .confirmationDialog(t("丟棄這份工作副本的所有改動？原資料夾不受影響。", "Discard every change in this task copy? The original folder is untouched."),
                            isPresented: Binding(get: { discardTopic != nil }, set: { if !$0 { discardTopic = nil } }),
                            presenting: discardTopic) { id in
            Button(t("丟棄工作副本", "Discard task copy"), role: .destructive) {
                if store.activeTopic(for: agent)?.id == id { store.discardDeskCopy(agent) }
            }
        }
        .confirmationDialog(t("已確認手動處理完畢？", "Confirm manual recovery?"),
                            isPresented: $confirmManualRecovery, presenting: manualRecovery) { confirmation in
            Button(t("移到垃圾桶並繼續", "Move to Trash and continue"), role: .destructive) {
                store.finishManualDeskRecovery(agent, topicID: confirmation.topicID, notice: confirmation.notice)
            }
        } message: { _ in
            Text(t("請先確認工作目錄裡的檔案已處理完成。復原紀錄和可辨識的快照會移到垃圾桶。不完整的工作副本也會保存在垃圾桶，下一輪會重新建立副本。",
                   "Check the files in your workspace first. The recovery record and identifiable snapshots will move to Trash. Any incomplete task copy will also be kept in Trash and recreated next round."))
        }
        .sheet(item: $undoReview) { review in
            interruptedUndoSheet(review)
        }
        .alert(t("重新命名話題", "Rename topic"), isPresented: $renaming) {
            TextField(t("話題名稱", "Topic name"), text: $renameText)
            Button(t("儲存", "Save")) { if let id = topic?.id { store.renameTopic(id, title: NamePresentation(language: lang).savedTopic(renameText)) } }
            Button(t("取消", "Cancel"), role: .cancel) {}
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            StudioAvatar(agent: agent, size: 40, running: busy)
            VStack(alignment: .leading, spacing: 3) {
                Text(memberName).font(.system(.title3, design: .rounded).weight(.bold))
                Text(t("成員工位 · ", "Member Desk · ") + (store.card(agent)?.executorName ?? agent.executor.rawValue))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            folderMenu
            topicMenu
            Button { model.openVendorDesktop(for: agent) } label: {
                Label(vendorButtonTitle, systemImage: "arrow.up.forward.app").lineLimit(1)
            }
            .fixedSize()
            .disabled(agent.executor == .unavailable)
            .help(t("僅開啟官方桌面 App；不傳送 AIROOM 對話、Token 或工作紀錄。若設定了工作目錄，將交由 App 自行確認存取。", "Opens the official desktop app only. Does not copy AIROOM conversations or credentials. An explicitly configured workspace may be offered to the app."))
            Button { store.newTopic(for: agent) } label: { Label(t("開新話題", "New Topic"), systemImage: "plus.bubble") }
                .fixedSize()
                .disabled(busy)
        }
        .padding(.horizontal, 21).padding(.vertical, 13)
        // The member's color lights the desk header from the left.
        .background {
            LinearGradient(colors: [agent.studioColor.opacity(scheme == .dark ? 0.16 : 0.13), agent.studioColor.opacity(0.0)],
                           startPoint: .leading, endPoint: .trailing)
        }
    }

    private var topicMenu: some View {
        Menu {
            Section(t("話題（舊話題已歸檔，可隨時翻回）", "Topics (archived topics can be reopened)")) {
                ForEach(store.topics(for: agent)) { item in
                    Button { store.openTopic(item.id) } label: {
                        Label("\(NamePresentation(language: lang).topic(item.title)) · \(item.updatedAt.formatted(date: .abbreviated, time: .shortened))",
                              systemImage: item.archived ? "archivebox" : "checkmark.circle.fill")
                    }
                    .disabled(!item.archived)
                }
            }
            Divider()
            Button { renameText = topic.map { NamePresentation(language: lang).topic($0.title) } ?? ""; renaming = true } label: {
                Label(t("重新命名目前話題…", "Rename current topic…"), systemImage: "pencil")
            }
            Button { if let id = topic?.id { memberLife.proposeMemories(topicID: id) } } label: {
                Label(t("請成員從這個話題提議記憶", "Ask for memory suggestions from this topic"), systemImage: "brain")
            }
            .disabled(agent.executor == .unavailable || topic.map { memberLife.proposingMemory.contains($0.id) || !$0.hasReplyForMemories } ?? true)
        } label: {
            Label(NamePresentation(language: lang).topic(topic?.title ?? TopicNaming.defaultTitle), systemImage: "text.bubble")
                .lineLimit(1).frame(maxWidth: 220)
        }
        .buttonStyle(.automatic)
        .disabled(busy)
    }

    private var folderMenu: some View {
        let folder = topic?.workFolder ?? ""
        return Menu {
            Button { store.setTopicFolder(agent, to: nil) } label: {
                Label(t("個人資料夾（直接修改）", "Personal folder (edited in place)"),
                      systemImage: folder.isEmpty ? "checkmark" : "person.crop.square")
            }
            Button { choosingFolder = true } label: {
                Label(t("選擇其他資料夾…（在任務副本裡修改）", "Choose another folder… (edited in a task copy)"), systemImage: "folder.badge.plus")
            }
            Divider()
            Button {
                if let url = store.deskFolderURL(for: agent) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } label: { Label(t("在 Finder 顯示目前工作資料夾", "Show working folder in Finder"), systemImage: "folder") }
        } label: {
            Label(folder.isEmpty ? t("個人資料夾", "Personal folder") : (folder as NSString).lastPathComponent,
                  systemImage: folder.isEmpty ? "person.crop.square" : "folder")
                .lineLimit(1).frame(maxWidth: 170)
        }
        .buttonStyle(.automatic)
        .disabled(busy || archiveStore.storage != .saved)
        .help(folder.isEmpty ? t("成員的私人空間，改動直接保存", "The member's own space; edits are saved directly")
                             : t("成員在任務副本裡修改，原資料夾在你套用前不會變動：", "Edits happen in a task copy; the original stays untouched until you apply: ") + folder)
    }

    /// Task-copy changes and round actions, shown above the composer.
    @ViewBuilder private var deskStrip: some View {
        if let topic, let notice = recoveryNotice {
            VStack(alignment: .leading, spacing: 8) {
                StudioNotice(icon: "exclamationmark.triangle", message: recoveryMessage(notice.action))
                HStack {
                    if notice.action == .recover {
                        Button(t("回復到操作前", "Recover previous state")) { store.recoverDesk(agent) }
                            .buttonStyle(.studioPrimary).disabled(busy)
                    } else if notice.canFinishManually {
                        Button(t("我已手動處理", "I finished manual recovery")) {
                            manualRecovery = ManualRecovery(topicID: topic.id, notice: notice)
                            confirmManualRecovery = true
                        }
                        .disabled(busy)
                    }
                    Button(t("在 Finder 顯示", "Show in Finder")) { store.revealDeskRecovery(notice.journal) }
                }
            }
        } else if let topic, !topic.workFolder.isEmpty, let failure = store.deskComparisonFailures[topic.id] {
            VStack(alignment: .leading, spacing: 8) {
                StudioNotice(icon: "exclamationmark.triangle", message: DeskPresentation(language: lang).comparisonFailure(failure.cause))
                HStack {
                    Button(t("在 Finder 顯示", "Show in Finder")) { store.revealDeskRecovery(failure.copy) }
                    Button(t("重新比對", "Compare again")) { store.refreshDesk(topic.id) }.disabled(busy)
                    if store.deskUndoable.contains(topic.id) { undoDeskButton }
                    Button(t("丟棄工作副本", "Discard copy"), role: .destructive) { discardTopic = topic.id }.disabled(busy)
                }.controlSize(.small)
            }
        } else if let topic {
            let changes = store.deskChanges[topic.id] ?? []
            let undoable = store.deskUndoable.contains(topic.id)
            if !changes.isEmpty || undoable {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: topic.workFolder.isEmpty ? "person.crop.square" : "doc.on.doc")
                        .foregroundStyle(agent.studioColor)
                    VStack(alignment: .leading, spacing: 4) {
                        if topic.workFolder.isEmpty {
                            Text(t("個人資料夾的改動已直接保存。", "Changes in the personal folder are saved directly."))
                                .font(.caption)
                        } else if changes.isEmpty {
                            Text(t("任務副本與原資料夾一致。", "The task copy matches the original folder.")).font(.caption)
                        } else {
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(changes.prefix(40)) { change in
                                        Label(change.path, systemImage: change.kind == .added ? "plus.circle"
                                              : change.kind == .deleted ? "minus.circle" : "pencil.circle")
                                            .font(.caption.monospaced()).lineLimit(1)
                                    }
                                    if changes.count > 40 { Text("… +\(changes.count - 40)").font(.caption2) }
                                }
                            } label: {
                                Text(t("任務副本有 \(changes.count) 個檔案變更，尚未寫回原資料夾", "\(changes.count) changed files in the task copy, not yet applied"))
                                    .font(.caption.weight(.semibold))
                            }
                        }
                    }
                    Spacer()
                    if !topic.workFolder.isEmpty && !changes.isEmpty {
                        Button(t("應用到原資料夾", "Apply to original")) { store.applyDeskChanges(agent) }
                            .buttonStyle(.studioPrimary).controlSize(.small)
                    }
                    if undoable { undoDeskButton }
                    if !topic.workFolder.isEmpty && !changes.isEmpty {
                        Button(t("丟棄工作副本", "Discard copy"), role: .destructive) { discardTopic = topic.id }
                            .controlSize(.small)
                    }
                }
                .disabled(busy)
                .padding(10)
                .background(agent.studioColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func recoveryMessage(_ action: DeskWorkspace.RecoveryNotice.Action) -> String {
        switch action {
        case .recover:
            return t("上次的寫回或撤銷沒有完成。", "The previous write-back or undo did not finish.")
        case .inspectLegacyWriteBack:
            return t("舊版寫回紀錄缺少可核對的基準。請在 Finder 查看紀錄並比對基準快照與原檔。",
                     "This older write-back record lacks a verifiable baseline. In Finder, inspect the record and compare the baseline snapshots with the original files.")
        case .inspectLegacyUndo:
            return t("舊版撤銷紀錄缺少操作前的工作副本。請在 Finder 查看撤銷紀錄和快照。",
                     "This older undo record lacks a copy of the pre-undo workspace. In Finder, inspect the undo record and snapshots.")
        case .inspectUnavailable:
            return t("目前無法讀取完整的復原資料。請在 Finder 查看紀錄和快照。",
                     "The complete recovery data is unavailable. In Finder, inspect the record and snapshots.")
        }
    }

    private var undoDeskButton: some View {
        Button(t("撤銷最近一輪", "Undo last round")) {
            undoSelection = []
            undoReview = store.requestDeskUndo(agent)
        }
        .controlSize(.small)
        .disabled(busy)
        .help(t("恢復到這一輪開始前的樣子；已寫回的原檔案也一起恢復", "Restore the state before this round, including files already applied"))
    }

    private func interruptedUndoSheet(_ review: DeskStore.InterruptedUndoReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("選擇要撤銷的檔案", "Choose files to undo")).font(.headline)
            Text(t("這一輪曾中斷，清單也可能包含 App 關閉期間的變更。", "This round was interrupted. The list may include changes made while the app was closed."))
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(review.changes) { change in
                        let action = change.kind == .added ? t("刪除", "Remove") : t("還原", "Restore")
                        Toggle(isOn: Binding(get: { undoSelection.contains(change.path) }, set: { selected in
                            if selected { undoSelection.insert(change.path) }
                            else { undoSelection.remove(change.path) }
                        })) {
                            Text(action + " · " + change.path).textSelection(.enabled)
                        }
                    }
                }
            }
            .frame(minHeight: 110, maxHeight: 300)
            HStack {
                Spacer()
                Button(t("取消", "Cancel")) { undoReview = nil }.keyboardShortcut(.cancelAction)
                Button(t("撤銷選取的檔案", "Undo selected files"), role: .destructive) {
                    store.undoDeskRound(agent, topicID: review.id, reviewedPaths: undoSelection)
                    undoReview = nil
                }
                .disabled(archiveStore.storage != .saved || undoSelection.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 510)
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 18) {
                    if store.messages(for: agent).isEmpty { emptyState }
                    ForEach(store.messages(for: agent)) { message in
                        messageRow(message).id(message.id)
                            .transition(StudioMotion.arrival(reduceMotion))
                    }
                }
                // New messages rise into place as they arrive.
                .animation(reduceMotion ? StudioMotion.ease() : StudioMotion.settle, value: store.messages(for: agent).count)
                .padding(.horizontal, 25).padding(.vertical, 22)
                .frame(maxWidth: 940)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: store.messages(for: agent).count) { _, _ in
                if let last = store.messages(for: agent).last?.id {
                    // A short glide shows where the new message came from; Reduce Motion jumps.
                    withAnimation(reduceMotion ? nil : StudioMotion.easeOut(0.25)) { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
        }
    }

    /// The attach button names only what this member's program can read, so a
    /// text-only member (DeepSeek) doesn't invite an image or PDF it will refuse.
    static func attachHelp(acceptsFiles: Bool, _ language: InterfaceLanguage) -> String {
        acceptsFiles
            ? StudioI18n.t("附上圖片、PDF 或文字檔", "Attach images, PDFs or text files", language)
            : StudioI18n.t("附上文字檔", "Attach text files", language)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            StudioAvatar(agent: agent, size: 66)
            Text(t("找 \(memberName) 聊聊吧", "Start a conversation with \(memberName)"))
                .font(.system(.title2, design: .rounded).weight(.bold))
            Text(acceptsFiles
                 ? t("可以附上圖片、PDF 或文字檔，也能直接把檔案拖進來。對話在本機加密保存。",
                     "Attach images, PDFs or text files, or drag them in. History is encrypted on this device.")
                 : t("可以附上文字檔，也能直接把檔案拖進來。對話在本機加密保存。",
                     "Attach text files, or drag them in. History is encrypted on this device."))
                .foregroundStyle(.secondary)
        }
        .padding(.top, 105)
        .frame(maxWidth: .infinity)
    }

    private func messageRow(_ message: ChatMessage) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if message.role == .user { Spacer(minLength: 42) }
            if message.role == .assistant { StudioAvatar(agent: agent, size: 34, running: busy) }
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(message.role == .user ? t("你", "You") : memberName)
                        .font(.caption.weight(.semibold))
                    if message.needsInterruptionLabel {
                        Text(t("回覆中斷", "Interrupted")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let used = message.modelUsed {
                        Text(used).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(StudioTheme.subtleFill(scheme), in: Capsule())
                            .help(t("這一輪實際使用的模型", "Model actually used for this reply"))
                    }
                    Spacer()
                    Text(message.createdAt, style: .time)
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if !message.attachments.isEmpty { attachmentStrip(message.attachments, removable: false) }
                if !message.body.isEmpty {
                    RichText(message.displayedBody(language: lang))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(14)
            .frame(maxWidth: 660, alignment: .leading)
            .studioCard(radius: StudioMetrics.radiusCard,
                        fill: message.role == .user ? nil : StudioTheme.surface(scheme))
            // Your own lines carry the member's color as a wash, like a reply slip.
            .overlay(RoundedRectangle(cornerRadius: StudioMetrics.radiusCard, style: .continuous)
                .fill(message.role == .user ? agent.studioColor.opacity(0.11) : .clear)
                .allowsHitTesting(false))
            if message.role == .assistant { Spacer(minLength: 42) }
        }
    }

    private func attachmentStrip(_ items: [ChatAttachment], removable: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    AttachmentChip(attachment: item, onRemove: {
                        store.removeDraftAttachment(item.id, from: agent)
                    }, removable: removable, loadData: { store.attachmentPreview(item.id) })
                    .id(store.inputTarget(for: agent).generation)
                }
            }
        }
    }

    // MARK: Composer

    private var draftEditor: some View {
        let target = store.inputTarget(for: agent)
        return DraftEditor(target: target, text: draft, protectsCommandReturn: true) { text, marked in
            // An input method can finish an edit after switching topics or restoring a backup.
            guard target == store.inputTarget(for: agent), archiveStore.storage.canEdit else { return }
            if composing != marked { composing = marked }
            guard !draft.utf8.elementsEqual(text.utf8) else { return }
            store.chatDrafts[agent] = text
            store.draftChanged(agent)
        }
        .onChange(of: target) { _, _ in composing = false }
    }

    private var composer: some View {
        VStack(spacing: 9) {
            deskStrip.disabled(archiveStore.storage != .saved)
            if let folder = topic?.workFolder, !folder.isEmpty {
                WithheldFilesNotice(folder: folder).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !pendingAttachments.isEmpty { attachmentStrip(pendingAttachments, removable: archiveStore.storage == .saved) }
            draftEditor
                .disabled(!archiveStore.storage.canEdit)
                .frame(minHeight: 72, maxHeight: 130)
                .padding(8)
                .studioCard(radius: 12)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(dropTargeted ? agent.studioColor : .clear, lineWidth: 2))
            HStack(spacing: 10) {
                Button { importing = true } label: { Image(systemName: "plus.circle") }
                    .buttonStyle(.borderless).disabled(busy || archiveStore.storage != .saved)
                    .help(Self.attachHelp(acceptsFiles: acceptsFiles, lang))
                if agent.executor != .unavailable { modelPickers }
                Spacer()
                Image(systemName: "lock.shield").foregroundStyle(.secondary)
                Text((topic?.workFolder.isEmpty ?? true ? t("個人資料夾", "Personal folder") : t("任務副本", "Task copy"))
                     + (topic.map { store.showsContinuation(for: $0) } == true ? t(" · 延續 CLI 對話", " · Continuing CLI session") : "")
                     + t(" · 不自動重送", " · No auto-retry"))
                    .font(.caption).foregroundStyle(.secondary)
                if busy {
                    Button(t("停止", "Stop"), role: .destructive) { store.stop(agent: agent) }
                }
                Button {
                    guard canSend else { return }
                    store.submit(to: agent)
                } label: {
                    Label(composing ? t("先完成選字", "Finish composing") : t("傳送", "Send"), systemImage: "arrow.up")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.studioPrimary)
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, 23).padding(.vertical, 15)
        .background(StudioTheme.secondary(scheme))
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard archiveStore.storage == .saved, !files.isEmpty, !busy else { return false }
            store.addAttachments(files, to: agent)
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private var modelPickers: some View {
        let current = topic?.model ?? ""
        // An empty choice inherits the member card's default, then the CLI's.
        let card = store.card(agent)
        let inherited = card?.defaultModel ?? ""
        let effective = current.isEmpty ? inherited : current
        // Efforts follow the chosen model (or the CLI default); some models report none.
        let (choices, efforts) = catalogStore.service.options(for: archiveStore.executor(of: agent), model: effective)
        let inheritedEffort = current.isEmpty ? card?.defaultEffort ?? "" : ""
        return HStack(spacing: 6) {
            Picker(t("模型", "Model"), selection: Binding(get: { current }, set: { value in
                let latest = catalogStore.service.choices(for: archiveStore.executor(of: agent))
                store.setTopicModel(agent, model: value, choices: latest)
            })) {
                if inherited.isEmpty {
                    Text(t("預設模型", "Default model")
                         + (choices.first(where: \.isDefault).map { "（\($0.title)）" } ?? "")).tag("")
                } else {
                    Text(t("成員預設", "Member default") + "（\(choices.first(where: { $0.id == inherited })?.title ?? inherited)）").tag("")
                }
                ForEach(choices) { choice in Text(choice.title).tag(choice.id) }
                if !current.isEmpty && !choices.contains(where: { $0.id == current }) { Text(current).tag(current) }
            }
            .labelsHidden().frame(width: 190)
            Button { model.refreshModelCatalogs([agent.executor]) } label: {
                if catalogStore.service.loading.contains(agent.executor) { ProgressView().controlSize(.mini) }
                else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.borderless)
            .help(t("重新向官方 CLI 讀取模型清單（CLI 更新後會出現新模型）", "Reload the model list from the official CLI (new models appear after a CLI update)"))
            Picker(t("思考程度", "Effort"), selection: Binding(get: { topic?.effort ?? "" },
                                                            set: { store.setTopicEffort(agent, effort: $0) })) {
                Text(inheritedEffort.isEmpty ? t("預設思考", "Default effort") : t("成員預設", "Member default") + "（\(inheritedEffort)）").tag("")
                ForEach(efforts, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().frame(width: 115)
            .disabled(efforts.isEmpty)
        }
        .disabled(busy)
        .help(t("只套用在這個話題", "Applies to this topic only"))
    }
}

/// Attachment pill; images show a thumbnail decrypted on demand.
private struct AttachmentChip: View {
    let attachment: ChatAttachment
    let onRemove: () -> Void
    let removable: Bool
    let loadData: @MainActor () -> LocalStateStore.AttachmentPreview
    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 6) {
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFill()
                    .frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: attachment.kind == .pdf ? "doc.richtext" : attachment.kind == .text ? "doc.text" : "photo")
                    .frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.fileName).font(.caption).lineLimit(1)
                Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if removable {
                Button(action: onRemove) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: 220, alignment: .leading)
        .background(StudioWell(), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .task(id: attachment.id) {
            guard attachment.kind == .image, thumbnail == nil,
                  let data = await AttachmentPreviewReader.read(loadData), !Task.isCancelled else { return }
            thumbnail = NSImage(data: data)
        }
    }
}
