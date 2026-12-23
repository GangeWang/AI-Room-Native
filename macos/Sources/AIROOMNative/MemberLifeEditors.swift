import SwiftUI
import AIROOMCore

// MARK: Long-term memory

struct MemoryEditor: View {
    @ObservedObject var store: MemberLifeStore
    let agent: MemberID
    @Binding var importing: Bool
    @State private var draft = ""
    @State private var editing: UUID?
    @State private var editText = ""
    private var lang: InterfaceLanguage { store.language }
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, lang) }

    var body: some View {
        if let member = store.card(agent) { editor(member) }
    }

    private func editor(_ member: MemberCard) -> some View {
        let activeCount = MemberLife.activeText(member.memories).count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("長期記憶", "Long-term memory")).font(.headline)
                Text(t("\(member.memories.filter { !$0.off }.count) 條啟用 · \(activeCount)/\(MemberLife.activeLimit) 字",
                       "\(member.memories.filter { !$0.off }.count) on · \(activeCount)/\(MemberLife.activeLimit) chars"))
                    .font(.caption).foregroundStyle(activeCount > MemberLife.activeLimit * 9 / 10 ? .orange : .secondary)
                Spacer()
                if member.executor != .unavailable {
                    Button { importing = true } label: {
                        Label(t("從 \(member.executor.shortName) 匯入", "Import from \(member.executor.shortName)"), systemImage: "square.and.arrow.down")
                    }
                }
            }
            Text(t("啟用的記憶會隨人物設定一起送給這位成員（書桌、茶歇室、圓桌、專案）。關掉的條目保留但不送出。",
                   "Entries that are on are sent with the persona in every room. Entries that are off are kept but not sent."))
                .font(.caption).foregroundStyle(.secondary)
            if !member.memoryProposals.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("\(member.name) 的提議（確認後才會加入）", "Suggested by \(member.name) (added only when kept)"))
                        .font(.subheadline.weight(.semibold))
                    ForEach(member.memoryProposals) { proposal in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(proposal.text).textSelection(.enabled)
                                if !proposal.origin.isEmpty { Text(NamePresentation(language: lang).memoryOrigin(proposal.origin)).font(.caption2).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button(t("保留", "Keep")) { store.resolveProposal(member.agent, id: proposal.id, keep: true) }
                            Button(t("不要", "Drop")) { store.resolveProposal(member.agent, id: proposal.id, keep: false) }
                        }
                    }
                }
                .padding(12)
                .background(member.agent.studioColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }
            if member.memories.isEmpty {
                Text(t("還沒有記憶。可以手寫、從官方 CLI 匯入，或在書桌話題選單請成員提議。",
                       "No memories yet. Write one, import from the official CLI, or ask the member to suggest some from a desk topic."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(member.memories) { entry in
                HStack(alignment: .top, spacing: 10) {
                    Toggle("", isOn: Binding(get: { !entry.off }, set: { on in
                        store.editMemories(member.agent) { list in
                            if let i = list.firstIndex(where: { $0.id == entry.id }) { list[i].off = !on }
                        }
                    })).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    VStack(alignment: .leading, spacing: 4) {
                        if editing == entry.id {
                            TextField("", text: $editText, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(2...8)
                            HStack {
                                Button(t("儲存", "Save")) {
                                    if store.updateMemory(member.agent, id: entry.id, text: editText) { editing = nil }
                                }.keyboardShortcut(.defaultAction)
                                Button(t("取消", "Cancel")) { editing = nil }
                            }
                        } else {
                            Text(entry.text).foregroundStyle(entry.off ? .secondary : .primary).textSelection(.enabled)
                        }
                        Text([MemberPresentation(language: lang).source(entry.source), NamePresentation(language: lang).memoryOrigin(entry.origin)].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if editing != entry.id {
                        Button { editText = entry.text; editing = entry.id } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless).help(t("編輯", "Edit"))
                        Button { store.editMemories(member.agent) { $0.removeAll { $0.id == entry.id } } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help(t("刪除", "Delete"))
                    }
                }
                Divider()
            }
            HStack(alignment: .top) {
                TextField(t("寫一條要記住的事，例如：喜歡先看結論再看細節", "Something to remember, e.g. prefers the conclusion first"),
                          text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...5)
                Button(t("加入", "Add")) { if store.addMemory(member.agent, text: draft) { draft = "" } }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onChange(of: member.agent) { _, _ in editing = nil; draft = "" }
    }
}

struct MemoryImportSheet: View {
    @ObservedObject var store: MemberLifeStore
    @Environment(\.dismiss) private var dismiss
    let agent: MemberID
    @State private var sources: [MemoryImportSource] = []
    @State private var source: String?
    @State private var candidates: [MemoryCandidate] = []
    @State private var picked: Set<Int> = []
    @State private var error: String?
    private var lang: InterfaceLanguage { store.language }
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, lang) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("匯入 \(agent.executor.shortName) 的記憶", "Import \(agent.executor.shortName) memories")).font(.title3.weight(.semibold))
            Text(agent.executor == .codex
                 ? t("只讀取 ~/.codex/memories/memory_summary.md 中關於你的段落（使用者畫像、偏好）。",
                     "Only the sections about you in ~/.codex/memories/memory_summary.md are read.")
                 : agent.executor == .deepseek
                 ? t("DeepSeek Harness 沒有可以匯入的記憶檔。", "DeepSeek Harness has no memory files to import.")
                 : agent.executor == .antigravity
                 ? t("Antigravity 沒有可以匯入的記憶檔。", "Antigravity has no memory files to import.")
                 : agent.executor == .zcode
                 ? t("ZCode 沒有可以匯入的記憶檔。", "ZCode has no memory files to import.")
                 : t("只讀取 ~/.claude/projects/*/memory/ 裡的記憶檔，不讀登入資料或對話紀錄。",
                     "Only memory files in ~/.claude/projects/*/memory/ are read — never credentials or transcripts."))
                .font(.caption).foregroundStyle(.secondary)
            if sources.isEmpty {
                Text(t("這台 Mac 上沒有找到可以匯入的記憶。", "No importable memory was found on this Mac.")).foregroundStyle(.secondary)
            } else {
                Text(t("來源", "Source")).font(.subheadline.weight(.semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(sources) { item in
                            Button { source = item.id } label: {
                                HStack {
                                    Image(systemName: source == item.id ? "largecircle.fill.circle" : "circle")
                                    Text(NamePresentation(language: lang).memoryOrigin(item.label)).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(t("\(item.count) 條", "\(item.count)")).font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 3)
                        }
                    }
                }
                .frame(height: min(168, CGFloat(sources.count) * 28))
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            if !candidates.isEmpty {
                HStack {
                    Text(t("選擇要加入的條目", "Pick entries to add")).font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(picked.count == candidates.count ? t("全不選", "None") : t("全選", "All")) {
                        picked = picked.count == candidates.count ? [] : Set(candidates.indices)
                    }.buttonStyle(.borderless)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(candidates.enumerated()), id: \.offset) { index, item in
                            Toggle(isOn: Binding(get: { picked.contains(index) },
                                                 set: { if $0 { picked.insert(index) } else { picked.remove(index) } })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.text).lineLimit(6)
                                    Text(NamePresentation(language: lang).memoryOrigin(item.origin)).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                .frame(minHeight: 160, maxHeight: 340)
            }
            HStack {
                Spacer()
                Button(t("取消", "Cancel")) { dismiss() }
                Button(t("匯入 \(picked.count) 條", "Import \(picked.count)")) {
                    store.importMemories(agent, picked.sorted().map { candidates[$0] })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear { sources = MemoryImport.sources(for: agent.executor) }
        .onChange(of: source) { _, id in
            candidates = []; picked = []; error = nil
            guard let id else { return }
            do {
                candidates = try MemoryImport.candidates(for: agent.executor, source: id)
                if candidates.isEmpty { error = t("這個來源沒有可匯入的條目。", "Nothing to import from this source.") }
            } catch { self.error = MemberPresentation(language: store.language).failure(error) }
        }
    }
}

// MARK: Daily life

struct LifeEditor: View {
    @ObservedObject var store: MemberLifeStore
    let agent: MemberID
    @State private var quirkDraft = ""
    private var lang: InterfaceLanguage { store.language }
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, lang) }

    var body: some View {
        if let member = store.card(agent) { editor(member) }
    }

    private func editor(_ member: MemberCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("日常生活", "Daily life")).font(.headline)
                Spacer()
                let period = MemberPresentation(language: lang).routine(RoutinePeriod.at(.now))
                Text(t("現在（\(period.title)）：", "Now (\(period.title)): ") + (MemberLife.status(member) ?? t("沒有設定", "not set")))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(t("作息、小習慣和關係是你為角色寫的設定：會顯示成成員狀態、用在閒聊和每日開場；成員會被告知這些不是真實發生的事。",
                   "Routine, habits and relations are character settings: shown as status and used for small talk and the daily greeting. Members are told they are not real events."))
                .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                ForEach(RoutinePeriod.allCases) { period in
                    let labels = MemberPresentation(language: lang).routine(period)
                    GridRow {
                        Text("\(labels.title) \(period.hours.from):00–\(period.hours.to):00").font(.callout).foregroundStyle(.secondary)
                        TextField(labels.example, text: Binding.editedText(
                            get: { store.card(member.agent)?.routine[period.rawValue] ?? "" },
                            set: { value in store.updateLife(member.agent) { $0.routine[period.rawValue] = value } }))
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(t("小習慣（最多 \(MemberLife.quirksMax) 個）", "Habits (up to \(MemberLife.quirksMax))")).font(.subheadline.weight(.semibold))
                if !member.quirks.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(member.quirks, id: \.self) { quirk in
                            HStack(spacing: 4) {
                                Text(quirk)
                                Button { store.updateLife(member.agent) { $0.quirks.removeAll { $0 == quirk } } } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                }.buttonStyle(.borderless)
                            }
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(member.agent.studioColor.opacity(0.14), in: Capsule())
                        }
                    }
                }
                HStack {
                    TextField(t("例如：轉筆", "e.g. spins a pen"), text: $quirkDraft).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        .onSubmit(addQuirk)
                    Button(t("加入", "Add"), action: addQuirk)
                        .disabled(quirkDraft.trimmingCharacters(in: .whitespaces).isEmpty || member.quirks.count >= MemberLife.quirksMax)
                }
            }
            let others = store.members.filter { $0.agent != member.agent }
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(t("和其他成員的關係", "Relations to teammates")).font(.subheadline.weight(.semibold))
                    ForEach(others) { other in
                        HStack {
                            Text(other.name).frame(width: 110, alignment: .leading)
                            TextField(t("例如：老搭檔，常互相吐槽", "e.g. old partners who tease each other"), text: Binding.editedText(
                                get: { store.card(member.agent)?.relations.first { $0.agent == other.agent }?.text ?? "" },
                                set: { value in store.updateLife(member.agent) { card in
                                    card.relations.removeAll { $0.agent == other.agent }
                                    card.relations.append(MemberRelation(agent: other.agent, text: value))
                                } }))
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }
            }
        }
        .onChange(of: member.agent) { _, _ in quirkDraft = "" }
    }

    private func addQuirk() {
        let quirk = quirkDraft.trimmingCharacters(in: .whitespaces)
        guard !quirk.isEmpty, let member = store.card(agent), member.quirks.count < MemberLife.quirksMax else { return }
        store.updateLife(member.agent) { $0.quirks.append(quirk) }
        quirkDraft = ""
    }
}
