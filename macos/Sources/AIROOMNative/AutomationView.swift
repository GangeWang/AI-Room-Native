import SwiftUI
import AIROOMCore
import AIROOMWording

struct AutomationView: View {
    @ObservedObject var store: AutomationStore
    @Environment(\.colorScheme) private var scheme
    @State private var form = ScheduleForm()

    private var english: Bool { store.language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    private func describe(_ item: ScheduledActivity) -> String {
        switch item.kind {
        case .daily: return t("每天 ", "Daily ") + String(format: "%02d:%02d", item.hour, item.minute)
        case .once: return t("一次 · ", "Once · ") + (item.onceAt?.formatted(date: .abbreviated, time: .shortened) ?? "—")
        case .interval: return t("每 \(item.intervalMinutes) 分鐘", "Every \(item.intervalMinutes) min")
        }
    }

    var storageNotice: String? {
        switch store.storage {
        case .saved: return nil
        case .memoryOnly:
            return t("目前只在記憶體中編輯，無法建立或修改排程。開關與刪除只在本次開啟期間有效。",
                     "Schedules cannot be created or edited in memory-only mode. Toggles and deletions last only for this session.")
        case .unavailable:
            return t("存檔暫時無法使用，排程與自動對話設定僅供查看。",
                     "Saving is unavailable. Schedules and automatic chat settings are read-only.")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StudioPageHeading(title: t("排程與自動對話", "Schedules & Auto Chat"),
                    subtitle: t("只有 App 執行時才檢查（關掉視窗後在選單列仍會執行）；錯過的觸發不補發。", "Checked only while the app runs (the menu bar keeps it running); missed triggers are never replayed."))
                if let storageNotice {
                    StudioNotice(icon: "lock.fill", message: storageNotice)
                }
                StudioPanel {
                    VStack(alignment: .leading, spacing: 13) {
                        Text(form.editing == nil ? t("建立排程", "New schedule") : t("編輯排程", "Edit schedule")).font(.headline)
                        TextField(t("排程名稱", "Task name"), text: $form.title)
                        Picker(t("類型", "Action"), selection: $form.action) {
                            Text(t("提醒", "Reminder")).tag(ScheduleAction.reminder)
                            Text(t("讓 AI 在聊天室回應", "AI room message")).tag(ScheduleAction.roomMessage)
                        }
                        .pickerStyle(.segmented)
                        TextField(t("內容或提示詞", "Message or prompt"), text: $form.text)
                        Picker(t("觸發方式", "Trigger"), selection: $form.kind) {
                            Text(t("每天", "Daily")).tag(ScheduleKind.daily)
                            Text(t("一次", "Once")).tag(ScheduleKind.once)
                            Text(t("固定間隔", "Interval")).tag(ScheduleKind.interval)
                        }
                        .pickerStyle(.segmented)
                        HStack {
                            switch form.kind {
                            case .daily:
                                Picker(t("小時", "Hour"), selection: $form.hour) {
                                    ForEach(0..<24, id: \.self) { value in Text(String(format: "%02d", value)).tag(value) }
                                }.frame(width: 125)
                                Picker(t("分鐘", "Minute"), selection: $form.minute) {
                                    ForEach(0..<60, id: \.self) { value in Text(String(format: "%02d", value)).tag(value) }
                                }.frame(width: 125)
                            case .once:
                                DatePicker(t("時間", "At"), selection: $form.onceAt, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                                    .frame(maxWidth: 300)
                            case .interval:
                                Stepper(t("每 \(form.interval) 分鐘", "Every \(form.interval) min"), value: $form.interval,
                                        in: ScheduledActivity.intervalRange, step: 5)
                                    .frame(maxWidth: 220)
                            }
                            if form.action == .roomMessage {
                                Picker(t("回覆成員", "Responder"), selection: $form.target) {
                                    Text(t("所有在場成員", "All present")).tag(nil as MemberID?)
                                    ForEach(store.enabledMemberIDs) { agent in
                                        Text(agent.shortName).tag(Optional(agent))
                                    }
                                }.frame(maxWidth: 200)
                            }
                            Spacer()
                            if form.editing != nil {
                                Button(t("取消編輯", "Cancel")) { form.reset() }
                            }
                            Button(form.editing == nil ? t("建立排程", "Add schedule") : t("儲存修改", "Save")) {
                                form.save(in: store)
                            }.buttonStyle(.studioPrimary).disabled(form.title.isEmpty || form.text.isEmpty)
                        }
                        if form.action == .roomMessage {
                            Text(t("「讓 AI 在聊天室回應」會送到建立時所在的茶歇室話題，並使用成員額度。", "AI room messages go to the lounge topic open when the schedule is made, and use member quota."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!store.storage.canPersist)
                StudioPanel {
                    VStack(alignment: .leading, spacing: 13) {
                        HStack {
                            Text(t("現有任務", "Schedules")).font(.headline)
                            Spacer()
                            Toggle(t("全部暫停", "Pause all"), isOn: Binding(get: { store.schedulesPaused },
                                                                          set: { store.setSchedulesPaused($0) }))
                                .toggleStyle(.switch)
                                .help(t("暫停期間到點的任務會跳過，恢復後也不補發。", "Triggers that come due while paused are skipped and not replayed."))
                        }
                        if store.schedules.isEmpty {
                            Text(t("尚未建立排程", "No schedules yet")).foregroundStyle(.secondary)
                        }
                        ForEach(store.schedules) { item in
                            HStack(spacing: 10) {
                                Toggle(isOn: Binding(
                                    get: { store.schedules.first(where: { $0.id == item.id })?.enabled ?? false },
                                    set: { store.setSchedule(id: item.id, enabled: $0) })) {
                                    VStack(alignment: .leading) {
                                        Text(item.name).font(.subheadline.weight(.semibold))
                                        Text(describe(item) + " · " + item.text)
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        if let next = LocalAutomation.next(item, now: .now) {
                                            Text(t("下次：", "Next: ") + next.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                }.toggleStyle(.checkbox)
                                Spacer()
                                Button(t("編輯", "Edit")) { form.edit(item) }.buttonStyle(.borderless)
                                    .disabled(!store.storage.canPersist)
                                Button(role: .destructive) {
                                    form.delete(item.id, from: store)
                                } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                            }
                            Divider()
                        }
                    }
                }
                StudioPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(t("最近觸發", "Recent triggers")).font(.headline)
                        if store.scheduleRuns.isEmpty {
                            Text(t("暫無觸發記錄。", "No triggers yet.")).foregroundStyle(.secondary)
                        }
                        ForEach(store.scheduleRuns.reversed().prefix(20)) { run in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(run.at.formatted(date: .abbreviated, time: .shortened)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Text(run.outcome == .done ? t("已完成", "Done") : run.outcome == .skipped ? t("已跳過", "Skipped") : t("失敗", "Failed"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(run.outcome == .done ? .green : run.outcome == .skipped ? .secondary : .orange)
                                Text(run.name).font(.caption)
                                Text(SystemNotePresentation(language: english ? .english : .zhTW).scheduleOutcome(run.reason)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
                StudioPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(t("每日開場", "Daily greeting")).font(.headline)
                        Toggle(t("每天第一次打開 AIROOM 時，由成員輪流在茶歇室問候你", "The first time you open AIROOM each day, a member greets you in the lounge"),
                               isOn: Binding(get: { store.dailyOpeningEnabled },
                                             set: { store.configureDailyOpening(enabled: $0) }))
                        Text(t("從下一天開始生效；會提到昨天房間裡確實說過的事，不會編造。每次一則、一次呼叫。",
                               "Starts the next day. It may mention what was actually said in the room yesterday. One line, one call."))
                            .font(.caption).foregroundStyle(.secondary)
                        Divider()
                        Text(t("成員閒聊", "Member small talk")).font(.headline)
                        Toggle(t("兩位成員依作息和關係設定，在茶歇室輕鬆聊兩句", "Two members exchange two lines in the lounge, based on their routines and relations"), isOn: Binding(
                            get: { store.autoChat.enabled },
                            set: { enabled in store.configureIdleChat(enabled: enabled,
                                intervalMinutes: store.autoChat.intervalMinutes,
                                dailyLimit: store.autoChat.dailyLimit) }))
                        HStack(spacing: 18) {
                            Stepper(t("每 \(store.autoChat.intervalMinutes) 分鐘", "Every \(store.autoChat.intervalMinutes) min"),
                                value: Binding(get: { store.autoChat.intervalMinutes },
                                               set: { store.configureIdleChat(enabled: store.autoChat.enabled,
                                                     intervalMinutes: $0, dailyLimit: store.autoChat.dailyLimit) }),
                                in: 60...1440, step: 60)
                            Stepper(t("每天上限 \(store.autoChat.dailyLimit) 次", "Daily cap \(store.autoChat.dailyLimit)"),
                                value: Binding(get: { store.autoChat.dailyLimit },
                                               set: { store.configureIdleChat(enabled: store.autoChat.enabled,
                                                     intervalMinutes: store.autoChat.intervalMinutes, dailyLimit: $0) }),
                                in: 1...6)
                        }
                        Text(t("若想讓 Claude 和 Codex 長時間互相接話、回應觀眾，請到「直播間」開始 AI 直播。",
                               "For continuous multi-agent co-hosting and viewer comments, go live from the Live Room."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(!store.storage.canEdit)
            .padding(StudioMetrics.page)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
    }
}
