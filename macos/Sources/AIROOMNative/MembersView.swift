import SwiftUI
import AIROOMCore

struct MembersView: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @EnvironmentObject private var activity: AgentActivity
    @EnvironmentObject private var notices: WorkbenchStatus
    @Environment(\.colorScheme) private var scheme
    @State private var selected: MemberID = .claude
    @State private var editingCrop = false
    @State private var importing = false
    @State private var personaFile: PersonaFile?
    @State private var confirmingReset = false
    @State private var confirmingRemove = false
    @State private var adding = false
    private var lang: InterfaceLanguage { archiveStore.archive.settings.language }
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, lang) }

    /// The line under a member's settings: where a change goes now.
    static func saveHint(_ storage: StorageStatus, _ language: InterfaceLanguage) -> String {
        switch storage {
        case .saved:
            return StudioI18n.t("修改會直接儲存，下一次呼叫生效。",
                                "Changes save as you type and apply from the next call.", language)
        case .memoryOnly:
            return StudioI18n.t("目前只在記憶體：修改下一次呼叫就生效，但不會寫進存檔，結束 App 後會遺失。",
                                "In memory only: changes apply from the next call but are not saved, and are lost when the app quits.",
                                language)
        case .unavailable:
            return StudioI18n.t("存檔目前無法使用，暫時不能修改。",
                                "Storage is unavailable, so changes can't be made for now.", language)
        }
    }

    private func memberBinding(_ member: MemberCard) -> Binding<MemberCard> {
        Binding(
            get: { archiveStore.archive.members.first(where: { $0.id == member.id }) ?? member },
            set: { model.updateMember($0) }
        )
    }
    private var current: MemberCard? { archiveStore.archive.members.first(where: { $0.agent == selected }) }
    private func takeFocus() {
        if let agent = model.focusedMember { selected = agent; model.focusedMember = nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 21) {
                StudioPageHeading(title: t("團隊與人物卡", "Team & Member Cards"),
                    subtitle: t("人物形象與個性在這裡設定；登入資料由官方 CLI 管理。", "Customize each member's appearance and persona. Authentication remains with the official CLI."))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 260), spacing: 16, alignment: .top)],
                          alignment: .leading, spacing: 16) {
                    ForEach(archiveStore.memberIDs) { agent in
                        let name = archiveStore.archive.members.first(where: { $0.agent == agent })?.name ?? agent.shortName
                        Button { selected = agent } label: {
                            StudioHoverReader { hovering in
                            VStack(alignment: .leading, spacing: 8) {
                                StudioReliefPortrait(agent: agent, topInset: 10, lifted: hovering)
                                    .frame(height: 200)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .contentShape(Rectangle())
                                Text(name).font(StudioType.sectionTitle)
                                let hidden = archiveStore.card(agent)?.cardHidden == true
                                Text(agent.executor.rawValue + (hidden ? t(" · 人物卡已隱藏", " · Card hidden") : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                                if let motto = archiveStore.card(agent)?.motto, !motto.isEmpty {
                                    Text(NamePresentation(language: archiveStore.archive.settings.language).quoted(motto: motto)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .studioCard(radius: StudioMetrics.radiusPanel)
                            .overlay(RoundedRectangle(cornerRadius: StudioMetrics.radiusPanel, style: .continuous)
                                .strokeBorder(selected == agent ? agent.studioColor
                                              : agent.studioColor.opacity(hovering ? 0.5 : 0), lineWidth: 2))
                            }
                        }
                        .buttonStyle(.studioPressable)
                    }
                    Button { adding = true } label: {
                        VStack(spacing: 10) {
                            Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 34, weight: .light))
                            Text(t("新增成員", "Add member")).font(.headline)
                            Text(t("可套用 DS、Gemini、Kimi、GLM 等形象", "Start from DS, Gemini, Kimi, GLM and more"))
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 250)
                        .background(StudioTheme.surface(scheme).opacity(0.6), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusPanel, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: StudioMetrics.radiusPanel, style: .continuous).strokeBorder(StudioTheme.amber.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
                    }
                    .buttonStyle(.studioPressable)
                    .disabled(!archiveStore.storage.canEdit)
                }
                if let member = current {
                    // The editor's switches, segments and links take the member's own colour.
                    Group {
                        StudioPanel {
                            VStack(alignment: .leading, spacing: 16) {
                                HStack {
                                    StudioAvatar(agent: selected, size: 42)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(t("編輯人物卡", "Edit Member Card")).font(.headline)
                                        Text(member.executorName).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button {
                                        editingCrop = true
                                    } label: {
                                        Label(t("調整頭像", "Adjust Avatar"), systemImage: "crop.rotate")
                                    }
                                    .disabled(!archiveStore.storage.canEdit)
                                    Toggle(t("隱藏人物卡", "Hide card"), isOn: memberBinding(member).cardHidden)
                                        .toggleStyle(.switch)
                                        .help(t("只是不顯示在首頁和側欄；成員照常參與聊天和工作。", "Only leaves the card off the home page and sidebar; the member still takes part."))
                                    Toggle(t("啟用成員", "Enable Member"), isOn: memberBinding(member).enabled)
                                        .toggleStyle(.switch)
                                        .disabled(member.executor == .unavailable)
                                }
                                Divider()
                                HStack(alignment: .top, spacing: 14) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(t("顯示名稱", "Display Name")).font(.subheadline.weight(.semibold))
                                        TextField(t("顯示名稱", "Display Name"), text: memberBinding(member).name.ignoringTextEcho)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(t("怎麼稱呼你", "What they call you")).font(.subheadline.weight(.semibold))
                                        TextField(t("留空就叫你「\(archiveStore.archive.settings.ownerName)」", "Empty: \(archiveStore.archive.settings.ownerName)"),
                                                  text: memberBinding(member).userTitle.ignoringTextEcho)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                }
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(t("一句話介紹", "One-line intro")).font(.subheadline.weight(.semibold))
                                    TextField(t("會顯示在團隊卡片上", "Shown on the team cards"), text: .editedText(
                                        get: { NamePresentation(language: archiveStore.archive.settings.language).motto(member.motto) },
                                        set: { memberBinding(member).motto.wrappedValue = $0 }))
                                        .textFieldStyle(.roundedBorder)
                                }
                                MemberColorPicker(member: member, color: memberBinding(member).color)
                                MemberExecutorPicker(member: member)
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(t("人物性格與分工提示", "Persona & Role Instructions")).font(.subheadline.weight(.semibold))
                                        Spacer()
                                        if member.executor != .unavailable {
                                            Button {
                                                if let file = PersonaFile.read(for: member.executor) { personaFile = file }
                                                else { notices.message = t("沒有找到 \(PersonaFile.location(for: member.executor).path)，或檔案是空的。",
                                                                               "\(PersonaFile.location(for: member.executor).path) was not found or is empty.") }
                                            } label: {
                                                Label(t("從 \(PersonaFile.location(for: member.executor).lastPathComponent) 匯入…", "Import from \(PersonaFile.location(for: member.executor).lastPathComponent)…"),
                                                      systemImage: "square.and.arrow.down")
                                            }
                                            .buttonStyle(.borderless).font(.caption)
                                        }
                                    }
                                    StoredTextEditor(record: member.id,
                                                     generation: { model.memberLife.personaGeneration(for: member.id) },
                                                     text: memberBinding(member).persona)
                                        .disabled(!archiveStore.storage.canEdit)
                                        .frame(minHeight: 135)
                                        .font(.body).scrollContentBackground(.hidden)
                                        .padding(9)
                                        .background(StudioTheme.secondary(scheme), in: RoundedRectangle(cornerRadius: 10))
                                    if member.persona.isEmpty, member.look?.suggestedPersona != nil {
                                        Button(t("填入範本人設", "Use template persona")) {
                                            guard var card = current, card.id == member.id, card.persona.isEmpty,
                                                  let persona = card.look?.suggestedPersona(in: archiveStore.archive.settings.language) else { return }
                                            card.persona = persona
                                            model.updateMember(card)
                                        }
                                        .disabled(!archiveStore.storage.canEdit)
                                        .buttonStyle(.borderless).font(.caption)
                                    }
                                }
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(t("聊天時的發言傾向", "Speaking preference in chat")).font(.subheadline.weight(.semibold))
                                    Picker("", selection: Binding(get: { member.talkativeness },
                                                                  set: { value in model.memberLife.updateLife(member.agent) { $0.talkativeness = value } })) {
                                        ForEach(Talkativeness.allCases) {
                                            Text(MemberPresentation(language: lang).talkativeness($0)).tag($0)
                                        }
                                    }
                                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
                                }
                                if member.executor != .unavailable { MemberDefaultsPicker(member: member) }
                                Divider()
                                HStack {
                                    Button(role: .destructive) { confirmingReset = true } label: {
                                        Label(t("恢復預設資料", "Restore defaults"), systemImage: "arrow.counterclockwise")
                                    }
                                    .disabled(!archiveStore.storage.canEdit)
                                    if !member.agent.isBuiltIn {
                                        Button(role: .destructive) { confirmingRemove = true } label: {
                                            Label(t("刪除成員", "Remove member"), systemImage: "trash")
                                        }
                                        .disabled(!archiveStore.storage.canEdit || activity.busyAgents.contains(member.agent))
                                    }
                                    Spacer()
                                    Text(Self.saveHint(archiveStore.storage, lang))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        StudioPanel { MemberArtworkEditor(member: member, editingCrop: $editingCrop) }
                        StudioPanel { MemoryEditor(store: model.memberLife, agent: member.agent, importing: $importing) }
                        StudioPanel { LifeEditor(store: model.memberLife, agent: member.agent) }
                    }
                    .tint(member.agent.studioColor)
                }
            }
            .padding(StudioMetrics.page)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .onAppear { takeFocus() }
        .onChange(of: model.focusedMember) { _, _ in takeFocus() }
        .sheet(isPresented: $importing) {
            MemoryImportSheet(store: model.memberLife, agent: selected)
        }
        .sheet(item: $personaFile) { file in
            PersonaImportSheet(file: file) {
                guard archiveStore.storage.canEdit, var updated = current else { return }
                model.memberLife.willReplacePersona(updated.id)
                updated.persona = file.text
                model.updateMember(updated)
                notices.message = t("已匯入 \(file.path)。", "Imported \(file.path).")
            }
        }
        .confirmationDialog(t("把 \(current?.name ?? "") 恢復成預設資料？", "Restore \(current?.name ?? "") to defaults?"),
                            isPresented: $confirmingReset) {
            Button(t("恢復預設資料", "Restore defaults"), role: .destructive) { model.resetMember(selected) }
            Button(t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(t("人設、稱呼、介紹、代表色、預設模型、記憶、日常生活和上傳的圖片都會清除；啟用狀態保留。",
                   "Persona, address, intro, color, default model, memories, daily life and uploaded pictures are cleared; enabled stays."))
        }
        .confirmationDialog(t("刪除 \(current?.name ?? "")？", "Remove \(current?.name ?? "")?"), isPresented: $confirmingRemove) {
            Button(t("刪除成員", "Remove member"), role: .destructive) {
                let agent = selected
                model.removeMember(agent)
                if archiveStore.card(agent) == nil { selected = .claude }
            }
            Button(t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(t("人物卡和 TA 的工位話題會一起刪除，無法復原。茶歇室、圓桌和專案裡 TA 說過的話會保留。",
                   "The card and their desk topics are deleted for good. What they said in rooms, roundtables and projects stays."))
        }
        .sheet(isPresented: $adding) {
            AddMemberSheet { agent in selected = agent }
        }
        .sheet(isPresented: $editingCrop) {
            if let member = current {
                if let source = archiveStore.memberImages.avatarSource(member.agent) {
                    AvatarCropEditor(agent: member.agent, source: source) { newCrop in
                        guard var updated = archiveStore.card(member.agent) else { return }
                        if source.isUploadedAvatar { updated.avatarImageCrop = newCrop } else { updated.avatarCrop = newCrop }
                        model.updateMember(updated)
                    }
                }
            }
        }
    }
}

// MARK: Card details

/// The member's color: a few swatches, any color, or back to the built-in one.
private struct MemberColorPicker: View {
    @EnvironmentObject private var archiveStore: ArchiveStore
    let member: MemberCard
    @Binding var color: String
    private static let swatches = ["#d9692f", "#7b6fd6", "#3c66d9", "#2b8a98", "#a35bdb", "#c2456b", "#3f8a5c", "#b8862b", "#5e6b7a"]
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("代表色", "Color")).font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                ForEach(Self.swatches, id: \.self) { hex in
                    Button { color = hex } label: {
                        Circle().fill(Color(hex: hex) ?? .gray).frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(.primary.opacity(color.lowercased() == hex ? 0.8 : 0), lineWidth: 2).padding(-3))
                    }
                    .buttonStyle(.studioPressable)
                    .accessibilityLabel(t("代表色 \(hex)", "Color \(hex)"))
                }
                ColorPicker("", selection: Binding(get: { member.agent.studioColor },
                                                   set: { if let hex = $0.hexString { color = hex } }), supportsOpacity: false)
                    .labelsHidden()
                    .help(t("自訂顏色", "Custom color"))
                if !color.isEmpty {
                    Button(t("用回原本顏色", "Use the original color")) { color = "" }.buttonStyle(.borderless).font(.caption)
                }
            }
        }
    }
}

/// Which model and effort this member uses when a topic or room doesn't choose.
private struct MemberDefaultsPicker: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @EnvironmentObject private var catalogStore: ServiceStore<ModelCatalogLoader>
    let member: MemberCard
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    private func save(_ change: (inout MemberCard) -> Void) {
        guard var card = archiveStore.card(member.agent) else { return }
        change(&card)
        model.updateMember(card)
    }

    var body: some View {
        let choices = catalogStore.service.choices(for: archiveStore.executor(of: member.agent))
        let current = member.defaultModel
        let chosen = current.isEmpty ? choices.first(where: \.isDefault) : choices.first(where: { $0.id == current })
        let efforts = chosen?.efforts ?? (member.executor == .claude ? ModelCatalog.claudeEfforts : [])
        VStack(alignment: .leading, spacing: 6) {
            Text(t("這位成員預設的模型與思考程度", "This member's default model and effort")).font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                Picker(t("模型", "Model"), selection: Binding(get: { current }, set: { value in
                    save { card in
                        card.defaultModel = value
                        let allowed = (value.isEmpty ? choices.first(where: \.isDefault) : choices.first(where: { $0.id == value }))?.efforts ?? []
                        if !card.defaultEffort.isEmpty, !allowed.isEmpty, !allowed.contains(card.defaultEffort) { card.defaultEffort = "" }
                    }
                })) {
                    Text(t("跟隨 CLI 設定", "Follow the CLI") + (choices.first(where: \.isDefault).map { "（\($0.title)）" } ?? "")).tag("")
                    ForEach(choices) { choice in Text(choice.title).tag(choice.id) }
                    if !current.isEmpty && !choices.contains(where: { $0.id == current }) { Text(current).tag(current) }
                }
                .labelsHidden().frame(width: 230)
                Button { model.refreshModelCatalogs([member.executor]) } label: {
                    if catalogStore.service.loading.contains(member.executor) { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .buttonStyle(.borderless)
                .help(t("重新向官方 CLI 讀取模型清單", "Reload the model list from the official CLI"))
                Picker(t("思考程度", "Effort"), selection: Binding(get: { member.defaultEffort }, set: { value in save { $0.defaultEffort = value } })) {
                    Text(t("跟隨 CLI 設定", "Follow the CLI")).tag("")
                    ForEach(efforts, id: \.self) { Text($0).tag($0) }
                    if !member.defaultEffort.isEmpty && !efforts.contains(member.defaultEffort) { Text(member.defaultEffort).tag(member.defaultEffort) }
                }
                .labelsHidden().frame(width: 140)
                .disabled(efforts.isEmpty && member.defaultEffort.isEmpty)
            }
            Text(t("新話題、茶歇室、圓桌和專案會議室都用這個；話題裡另外選的模型優先。", "Used by new topics, the lounge, roundtables and the project room; a model picked in a topic wins."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Uploaded portrait and avatar, the portrait's framing, and the avatar crop.
private struct MemberArtworkEditor: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @Environment(\.colorScheme) private var scheme
    let member: MemberCard
    @Binding var editingCrop: Bool
    @State private var picking = false
    @State private var pickingAvatar = false
    /// The framing being dragged; saved when the slider is released.
    @State private var framing: (scale: Double, x: Double, y: Double)?
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    private var saved: (scale: Double, x: Double, y: Double) {
        (member.portraitScale ?? 1, member.portraitOffset?.x ?? 0, member.portraitOffset?.y ?? 0)
    }

    private func save(_ change: (inout MemberCard) -> Void) {
        guard var card = archiveStore.card(member.agent) else { return }
        change(&card)
        model.updateMember(card)
    }

    private func slider(_ title: String, _ key: WritableKeyPath<(scale: Double, x: Double, y: Double), Double>,
                        range: ClosedRange<Double>, format: (Double) -> String) -> some View {
        let value = (framing ?? saved)[keyPath: key]
        return VStack(alignment: .leading, spacing: 3) {
            HStack { Text(title).font(.caption); Spacer(); Text(format(value)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            Slider(value: Binding(get: { value }, set: { new in var f = framing ?? saved; f[keyPath: key] = new; framing = f }),
                   in: range) { editing in
                guard !editing, let f = framing else { return }
                save { card in
                    card.portraitScale = abs(f.scale - 1) < 0.005 ? nil : f.scale
                    card.portraitOffset = abs(f.x) < 0.002 && abs(f.y) < 0.002 ? nil : PortraitOffset(x: f.x, y: f.y)
                }
                framing = nil
            }
            .tint(member.agent.studioColor)
        }
    }

    var body: some View {
        let shown = framing ?? saved
        VStack(alignment: .leading, spacing: 12) {
            Text(t("立繪與頭像", "Portrait & avatar")).font(.headline)
            HStack(alignment: .top, spacing: 18) {
                StudioPortrait(agent: member.agent, preview: (shown.scale, PortraitOffset(x: shown.x, y: shown.y)))
                    .frame(width: 150, height: 220)
                    .background(member.agent.studioColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Button { pickingAvatar = false; picking = true } label: {
                            Label(member.portrait == nil ? t("上傳立繪…", "Upload portrait…") : t("更換立繪…", "Replace portrait…"), systemImage: "photo")
                        }
                        // Uploading a picture writes an encrypted attachment file; everything else
                        // here only changes the card, so it stays open while edits are in memory only.
                        .disabled(!archiveStore.storage.canPersist)
                        if member.portrait != nil {
                            Button(t("用回原版立繪", "Use the original portrait")) {
                                save { $0.portrait = nil; $0.portraitScale = nil; $0.portraitOffset = nil; $0.avatarCrop = nil }
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        StudioAvatar(agent: member.agent, size: 44)
                        Button { pickingAvatar = true; picking = true } label: {
                            Label(member.avatar == nil ? t("上傳單獨頭像…", "Upload separate avatar…") : t("更換頭像…", "Replace avatar…"), systemImage: "person.crop.circle")
                        }
                        .disabled(!archiveStore.storage.canPersist)
                        if member.avatar != nil {
                            Button(t("移除頭像", "Remove avatar")) { save { $0.avatar = nil; $0.avatarImageCrop = nil } }
                        }
                        Button { editingCrop = true } label: { Label(t("調整頭像…", "Adjust avatar…"), systemImage: "crop.rotate") }
                            .disabled(archiveStore.memberImages.avatarSource(member.agent) == nil)
                    }
                    slider(t("立繪大小", "Portrait size"), \.scale, range: MemberCard.portraitScaleRange) { "\(Int(($0 * 100).rounded()))%" }
                    slider(t("左右位置", "Horizontal"), \.x, range: -0.5...0.5) { String(format: "%+.0f%%", $0 * 100) }
                    slider(t("上下位置", "Vertical"), \.y, range: -0.5...0.5) { String(format: "%+.0f%%", $0 * 100) }
                    if member.portraitScale != nil || member.portraitOffset != nil {
                        Button(t("立繪位置恢復預設", "Reset portrait framing")) { save { $0.portraitScale = nil; $0.portraitOffset = nil } }
                            .buttonStyle(.borderless).font(.caption)
                    }
                }
            }
            Text(t("圖片會加密複製到 AIROOM 的資料夾，原檔不會被改動。支援 PNG、JPG、WebP，8 MB 以內。沒有單獨頭像時，頭像從立繪裁切。",
                   "Pictures are copied, encrypted, into AIROOM's folder; the originals stay untouched. PNG, JPG or WebP up to 8 MB. Without a separate avatar, the avatar is cut from the portrait."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(!archiveStore.storage.canEdit)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.png, .jpeg, .webP]) { result in
            guard case .success(let url) = result, let stored = model.storeMemberImage(url) else { return }
            if pickingAvatar { save { $0.avatar = stored; $0.avatarImageCrop = nil } }
            else { save { $0.portrait = stored; $0.portraitScale = nil; $0.portraitOffset = nil; $0.avatarCrop = nil } }
        }
    }
}

/// A CLI's instruction file is not always a persona: show it whole before it replaces anything.
private struct PersonaImportSheet: View {
    @EnvironmentObject private var archiveStore: ArchiveStore
    @Environment(\.dismiss) private var dismiss
    let file: PersonaFile
    let onImport: () -> Void
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("匯入前先看看", "Check before importing")).font(.title3.weight(.semibold))
            Text(file.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            Text(t("確認這是一段人設（身分、語氣、稱呼）。如果是工作規則或工具說明就不要匯入，否則成員可能照著去做。匯入會取代目前的人設。",
                   "Make sure this is a persona (identity, voice, how to address you). Don't import work rules or tool instructions, or the member may follow them. Importing replaces the current persona.")
                 + (file.truncated ? t("檔案較長，只保留前 \(MemberCard.personaLimit) 字。", " The file is long; only the first \(MemberCard.personaLimit) characters are kept.") : ""))
                .font(.callout)
            ScrollView {
                Text(file.text).font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(height: 300)
            .background(StudioWell(), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack {
                Spacer()
                Button(t("不匯入", "Don't import")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(t("用這段作為人設", "Use as persona")) { onImport(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 600)
    }
}

/// Which program a member runs on. Changing it starts their CLI conversations afresh.
struct MemberExecutorPicker: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @EnvironmentObject private var activity: AgentActivity
    let member: MemberCard
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("使用的程式", "Runs on")).font(.subheadline.weight(.semibold))
            if member.executor == .unavailable {
                StudioNotice(message: member.unavailableNotice(in: archiveStore.archive.settings.language))
            }
            Picker("", selection: Binding(get: { member.executor }, set: { model.setExecutor($0, for: member.agent) })) {
                if member.executor == .unavailable {
                    Text(t("不支援", "Unavailable")).tag(Executor.unavailable)
                }
                ForEach(Executor.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 440)
            .disabled(!archiveStore.storage.canEdit || activity.busyAgents.contains(member.agent))
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var note: String {
        if let planned = member.look?.plannedProgram {
            return t("這個形象原本是給 \(planned) 的；AIROOM 接上 \(planned) 之前，先由上面選的程式代跑。換程式後，TA 的對話會從頭開始（會帶上完整的前情），模型與思考程度也改回跟隨新程式的設定。",
                     "This look is meant for \(planned); until AIROOM supports it, the program above runs it. Switching programs starts their conversations afresh (with full context) and resets model and effort to the new program's defaults.")
        }
        return t("同一個程式可以給好幾位成員用，額度也一起算。換程式後，TA 的對話會從頭開始（會帶上完整的前情），模型與思考程度也改回跟隨新程式的設定。",
                 "Several members can share a program and its quota. Switching programs starts their conversations afresh (with full context) and resets model and effort to the new program's defaults.")
    }
}

/// A new member: pick a look, a program and a name.
struct AddMemberSheet: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let added: (MemberID) -> Void
    @State private var template: MemberTemplate? = MemberTemplate.named("deepseek")
    @State private var executor: Executor = MemberTemplate.named("deepseek")?.suggestedExecutor ?? .claude
    @State private var name = "DS"
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("新增成員", "Add member")).font(.title3.weight(.semibold))
            Text(t("先選一個形象（之後都能改），再選 TA 用哪個程式。", "Pick a look (all editable later), then the program they run on."))
                .font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                ForEach(MemberTemplate.all) { option in tile(option) }
                tile(nil)
            }
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(t("名字", "Name")).font(.subheadline.weight(.semibold))
                    TextField(t("名字", "Name"), text: $name).textFieldStyle(.roundedBorder).frame(width: 200)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(t("使用的程式", "Runs on")).font(.subheadline.weight(.semibold))
                    Picker("", selection: $executor) { ForEach(Executor.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 380)
                }
            }
            if let planned = template?.plannedProgram {
                StudioNotice(message: t("\(template?.name ?? "") 原本是給 \(planned) 的形象。AIROOM 還沒接上 \(planned)，先由 \(executor.rawValue) 代跑；接上之後可以在人物卡改過去。",
                                        "\(template?.name ?? "") is meant for \(planned). AIROOM doesn't run \(planned) yet, so \(executor.rawValue) stands in; switch on the card once it does."))
            }
            HStack {
                Spacer()
                Button(t("取消", "Cancel")) { dismiss() }
                Button(t("新增", "Add")) {
                    if let agent = model.addMember(template: template, executor: executor, name: name) { added(agent) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 620)
    }

    private func tile(_ option: MemberTemplate?) -> some View {
        let chosen = option?.id == template?.id
        let color = option.flatMap { Color(hex: $0.color) } ?? .secondary
        return Button {
            template = option
            name = option?.name ?? ""
            executor = option?.suggestedExecutor ?? .claude
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(color.opacity(0.15))
                    if let art = option?.art, let image = StudioAsset.image(art),
                       let crop = PortraitCropLayout.make(diameter: 56, sourceWidth: Double(image.size.width),
                                                          sourceHeight: Double(image.size.height), anchor: option!.face) {
                        Image(nsImage: image).resizable().interpolation(.high)
                            .frame(width: CGFloat(crop.imageWidth), height: CGFloat(crop.imageHeight))
                            .position(x: CGFloat(crop.centerX), y: CGFloat(crop.centerY))
                    } else {
                        Text(option.map { String($0.name.prefix(1)) } ?? "+")
                            .font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(color)
                    }
                }
                .frame(width: 56, height: 56).clipShape(Circle())
                Text(option?.name ?? t("空白", "Blank")).font(.caption.weight(.semibold))
                Text(option?.plannedProgram ?? (option == nil ? t("自己設定", "Your own") : option!.suggestedExecutor.rawValue))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(StudioTheme.surface(scheme), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chosen ? color : StudioTheme.border(scheme), lineWidth: chosen ? 2 : 1))
        }
        .buttonStyle(.studioPressable)
    }
}
