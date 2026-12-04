import Combine
import Foundation
import AIROOMCore

@MainActor
final class AutomationStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    private let quotas: AccountQuotaStore
    private let lounge: LoungeStore
    private let live: LiveStore
    private let notify: @MainActor (String, String) -> Void
    private var sharedChanges: AnyCancellable?
    private var scheduleTimer: Task<Void, Never>?

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus, quotas: AccountQuotaStore,
         lounge: LoungeStore, live: LiveStore, notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.quotas = quotas
        self.lounge = lounge
        self.live = live
        self.notify = notify
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
    private var storageAvailable: Bool { archiveStore.storageAvailable }
    private var roomRunning: Bool { activity.roomRunning }
    private var liveActive: Bool { activity.liveActive }
    private var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }
    var schedules: [ScheduledActivity] { archive.schedules }
    var schedulesPaused: Bool { archive.schedulesPaused }
    var scheduleRuns: [ScheduleRun] { archive.scheduleRuns }
    var dailyOpeningEnabled: Bool { archive.dailyOpening.enabled }
    var autoChat: AutoChatSettings { archive.autoChat }
    var language: InterfaceLanguage { archive.settings.language }
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }

    private func t(_ key: String) -> String { status.text(key, language: language) }
    private func persist() { archiveStore.persist() }

    func configureDailyOpening(enabled: Bool) {
        archive.dailyOpening.enabled = enabled
        archive.dailyOpening.roomID = lounge.activeRoom?.id ?? archive.dailyOpening.roomID
        persist()
    }

    func start(beforeSchedules: @escaping @MainActor (Date) -> Void) {
        guard scheduleTimer == nil else { return }
        scheduleTimer = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick(beforeSchedules: beforeSchedules)
                do { try await Task.sleep(nanoseconds: 15_000_000_000) }
                catch { break }
            }
        }
    }

    /// Adds a schedule, or replaces the one with `id`. Daily fires at hour:minute, once at `onceAt`,
    /// interval every `intervalMinutes` starting that long from now.
    func saveSchedule(id: UUID? = nil, name: String, text: String, kind: ScheduleKind = .daily, hour: Int, minute: Int,
                      onceAt: Date? = nil, intervalMinutes: Int = 60, action: ScheduleAction, target: MemberID?) {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard storageAvailable, (0...23).contains(hour), (0...59).contains(minute),
              !label.isEmpty, !message.isEmpty, message.count <= 8_000 else {
            statusMessage = "請填寫有效的排程名稱、時間與內容（最多 8000 字）。"; return
        }
        if kind == .once, (onceAt ?? .distantPast) <= .now { statusMessage = t("一次性排程要選未來的時間。"); return }
        do { try PrivacyGuard.validatePrompt(message) }
        catch { statusMessage = error.localizedDescription; return }
        let existing = id.flatMap { id in archive.schedules.firstIndex(where: { $0.id == id }) }
        var item = ScheduledActivity(id: existing.map { archive.schedules[$0].id } ?? UUID(), name: label, action: action, text: message,
            hour: hour, minute: minute, enabled: existing.map { archive.schedules[$0].enabled } ?? true,
            roomID: existing.flatMap { archive.schedules[$0].roomID } ?? lounge.activeRoom?.id, target: target,
            kind: kind, onceAt: kind == .once ? onceAt : nil, intervalMinutes: intervalMinutes)
        if kind == .interval { item.nextAt = Date.now.addingTimeInterval(TimeInterval(item.intervalMinutes * 60)) }
        if kind == .once { item.enabled = true }
        if let existing { archive.schedules[existing] = item } else { archive.schedules.append(item) }
        persist()
    }

    /// Records a trigger and moves the schedule on.
    private func finishSchedule(_ index: Int, _ outcome: ScheduleRun.Outcome, _ reason: String, now: Date) {
        let item = archive.schedules[index]
        archive.scheduleRuns.append(ScheduleRun(scheduleID: item.id, name: item.name, at: now, outcome: outcome, reason: reason))
        archive.scheduleRuns = Array(archive.scheduleRuns.suffix(40))
        LocalAutomation.advance(&archive.schedules[index], now: now)
        persist()
    }

    func setSchedulesPaused(_ paused: Bool) {
        archive.schedulesPaused = paused
        persist()
    }

    func setSchedule(id: UUID, enabled: Bool) {
        guard let index = archive.schedules.firstIndex(where: { $0.id == id }) else { return }
        archive.schedules[index].enabled = enabled
        // Switching an interval back on counts from now, so nothing missed while off fires at once.
        if enabled, archive.schedules[index].kind == .interval {
            archive.schedules[index].nextAt = Date.now.addingTimeInterval(TimeInterval(archive.schedules[index].intervalMinutes * 60))
        }
        persist()
    }

    func deleteSchedule(id: UUID) {
        archive.schedules.removeAll { $0.id == id }
        persist()
    }

    func configureIdleChat(enabled: Bool, intervalMinutes: Int, dailyLimit: Int) {
        guard !liveActive else { return }
        archive.autoChat.enabled = enabled
        archive.autoChat.roomID = lounge.activeRoom?.id
        archive.autoChat.intervalMinutes = min(1440, max(60, intervalMinutes))
        archive.autoChat.dailyLimit = min(6, max(1, dailyLimit))
        persist()
    }

    func tick(now: Date = .now, beforeSchedules: @MainActor (Date) -> Void = { _ in }) {
        guard storageAvailable else { return }
        beforeSchedules(now)
        for idx in archive.schedules.indices {
            let item = archive.schedules[idx]
            let due = LocalAutomation.evaluate(item, now: now)
            guard due != .notYet else { continue }
            if due == .missed {
                finishSchedule(idx, .skipped, t("約定的時間已錯過（App 關閉或 Mac 睡眠），這次跳過，不會補發。"), now: now)
                continue
            }
            if archive.schedulesPaused {
                finishSchedule(idx, .skipped, t("排程已全部暫停，這次跳過。"), now: now)
                continue
            }
            if item.action == .roomMessage {
                guard let roomID = item.roomID, let room = archive.rooms.first(where: { $0.id == roomID }) else {
                    finishSchedule(idx, .failed, t("找不到原本的聊天室，沒有送出。"), now: now)
                    continue
                }
                // A busy room keeps the trigger waiting; past the grace period it counts as missed.
                if roomRunning { continue }
                if liveActive {
                    // During a live show a scheduled message becomes a viewer-like
                    // prompt; it does not spawn a competing CLI process.
                    guard live.enqueueScheduledMessage(roomID: roomID, text: item.text) else { continue }
                } else {
                    lounge.dispatchRoomMessage(roomID: roomID, question: item.text,
                                        target: item.target, displayName: "定時任務")
                }
                finishSchedule(idx, .done, t("已送到「\(room.title)」。"), now: now)
            } else {
                statusMessage = "排程提醒 · \(item.name)：\(item.text)"
                notify(t("排程提醒 · \(item.name)"), item.text)
                finishSchedule(idx, .done, t("已提醒。"), now: now)
            }
        }
        // Occasional idle chat is distinct from the manually started, long-lived
        // co-host live show. It never resumes missed runs after app exit.
        let rule = archive.autoChat
        guard !roomRunning, !liveActive, let roomID = rule.roomID,
              let room = archive.rooms.first(where: { $0.id == roomID }) else { return }
        let enabledMembers = room.participants.filter { agent in
            archive.members.contains(where: { $0.enabled && $0.agent == agent })
        }
        let quotaOK = enabledMembers.allSatisfy { agent in
            guard let quota = quotas.quota(of: agent), quota.status == .ready,
                  quota.isFresh(at: now) else { return true } // unknown is not zero
            return !quota.windows.contains(where: \.exhausted)
        }
        guard enabledMembers.count >= 2,
              LocalAutomation.shouldAutoChat(rule, now: now, roomExists: true, quotaAvailable: quotaOK) else { return }
        archive.autoChat.lastFiredAt = now
        let key = LocalAutomation.dayKey(now)
        archive.autoChat.firedDays = archive.autoChat.firedDays.filter { $0.key >= LocalAutomation.dayKey(now.addingTimeInterval(-7 * 86_400)) }
        archive.autoChat.firedDays[key, default: 0] += 1
        persist()
        Task { await lounge.runMemberChat(roomID: roomID) }
    }
}
