import Foundation

/// Everything schedules and idle chat use from outside, passed in so tests can use stand-ins.
public struct AutomationServices {
    /// The lounge room in front now; new schedules and idle chat go there.
    public var activeRoomID: @MainActor () -> UUID?
    public var roomRunning: @MainActor () -> Bool
    public var liveActive: @MainActor () -> Bool
    /// Posts a message to a room and lets the members answer.
    public var post: @MainActor (_ roomID: UUID, _ text: String, _ target: MemberID?, _ displayName: String) -> Void
    /// Adds a scheduled line to the live show; false when the show runs in another room.
    public var enqueueLive: @MainActor (_ roomID: UUID, _ text: String) -> Bool
    /// Lets the members of a room chat among themselves once.
    public var memberChat: @MainActor (UUID) async -> Void
    /// A fresh reading at `now` says this member's official quota is used up.
    public var quotaExhausted: @MainActor (MemberID, Date) -> Bool
    /// A line for the status bar.
    public var report: @MainActor (String) -> Void
    /// Something the owner should see now: a title and a line.
    public var notify: @MainActor (String, String) -> Void

    public init(activeRoomID: @escaping @MainActor () -> UUID?, roomRunning: @escaping @MainActor () -> Bool,
                liveActive: @escaping @MainActor () -> Bool,
                post: @escaping @MainActor (UUID, String, MemberID?, String) -> Void,
                enqueueLive: @escaping @MainActor (UUID, String) -> Bool,
                memberChat: @escaping @MainActor (UUID) async -> Void,
                quotaExhausted: @escaping @MainActor (MemberID, Date) -> Bool,
                report: @escaping @MainActor (String) -> Void = { _ in },
                notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.activeRoomID = activeRoomID
        self.roomRunning = roomRunning
        self.liveActive = liveActive
        self.post = post
        self.enqueueLive = enqueueLive
        self.memberChat = memberChat
        self.quotaExhausted = quotaExhausted
        self.report = report
        self.notify = notify
    }
}

/// Schedules (daily, once, interval; messages or reminders), the daily opening and
/// occasional idle chat. Missed triggers are recorded and skipped, never made up later.
@MainActor
public final class AutomationEngine {
    private let state: any SavedStateHolding
    private let services: AutomationServices
    private var scheduleTimer: Task<Void, Never>?

    public init(state: any SavedStateHolding, services: AutomationServices) {
        self.state = state
        self.services = services
    }

    private var archive: SavedState {
        get { state.archive }
        set { state.archive = newValue }
    }
    private var roomRunning: Bool { services.roomRunning() }
    private var liveActive: Bool { services.liveActive() }
    private func t(_ key: String) -> String { LocalizedUI.text(key, language: archive.settings.language) }
    private func persist() { state.persist() }

    public func configureDailyOpening(enabled: Bool) {
        archive.dailyOpening.enabled = enabled
        archive.dailyOpening.roomID = services.activeRoomID() ?? archive.dailyOpening.roomID
        persist()
    }

    public func start(beforeSchedules: @escaping @MainActor (Date) -> Void) {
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
    public func saveSchedule(id: UUID? = nil, name: String, text: String, kind: ScheduleKind = .daily, hour: Int, minute: Int,
                      onceAt: Date? = nil, intervalMinutes: Int = 60, action: ScheduleAction, target: MemberID?) {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard state.storageAvailable, (0...23).contains(hour), (0...59).contains(minute),
              !label.isEmpty, !message.isEmpty, message.count <= 8_000 else {
            services.report("請填寫有效的排程名稱、時間與內容（最多 8000 字）。"); return
        }
        if kind == .once, (onceAt ?? .distantPast) <= .now { services.report(t("一次性排程要選未來的時間。")); return }
        do { try PrivacyGuard.validatePrompt(message) }
        catch { services.report(error.localizedDescription); return }
        let existing = id.flatMap { id in archive.schedules.firstIndex(where: { $0.id == id }) }
        var item = ScheduledActivity(id: existing.map { archive.schedules[$0].id } ?? UUID(), name: label, action: action, text: message,
            hour: hour, minute: minute, enabled: existing.map { archive.schedules[$0].enabled } ?? true,
            roomID: existing.flatMap { archive.schedules[$0].roomID } ?? services.activeRoomID(), target: target,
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

    public func setSchedulesPaused(_ paused: Bool) {
        archive.schedulesPaused = paused
        persist()
    }

    public func setSchedule(id: UUID, enabled: Bool) {
        guard let index = archive.schedules.firstIndex(where: { $0.id == id }) else { return }
        archive.schedules[index].enabled = enabled
        // Switching an interval back on counts from now, so nothing missed while off fires at once.
        if enabled, archive.schedules[index].kind == .interval {
            archive.schedules[index].nextAt = Date.now.addingTimeInterval(TimeInterval(archive.schedules[index].intervalMinutes * 60))
        }
        persist()
    }

    public func deleteSchedule(id: UUID) {
        archive.schedules.removeAll { $0.id == id }
        persist()
    }

    public func configureIdleChat(enabled: Bool, intervalMinutes: Int, dailyLimit: Int) {
        guard !liveActive else { return }
        archive.autoChat.enabled = enabled
        archive.autoChat.roomID = services.activeRoomID()
        archive.autoChat.intervalMinutes = min(1440, max(60, intervalMinutes))
        archive.autoChat.dailyLimit = min(6, max(1, dailyLimit))
        persist()
    }

    public func tick(now: Date = .now, beforeSchedules: @MainActor (Date) -> Void = { _ in }) {
        guard state.storageAvailable else { return }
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
                    guard services.enqueueLive(roomID, item.text) else { continue }
                } else {
                    services.post(roomID, item.text, item.target, "定時任務")
                }
                finishSchedule(idx, .done, t("已送到「\(room.title)」。"), now: now)
            } else {
                services.report("排程提醒 · \(item.name)：\(item.text)")
                services.notify(t("排程提醒 · \(item.name)"), item.text)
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
        // Unknown quota is not zero.
        let quotaOK = enabledMembers.allSatisfy { !services.quotaExhausted($0, now) }
        guard enabledMembers.count >= 2,
              LocalAutomation.shouldAutoChat(rule, now: now, roomExists: true, quotaAvailable: quotaOK) else { return }
        archive.autoChat.lastFiredAt = now
        let key = LocalAutomation.dayKey(now)
        archive.autoChat.firedDays = archive.autoChat.firedDays.filter { $0.key >= LocalAutomation.dayKey(now.addingTimeInterval(-7 * 86_400)) }
        archive.autoChat.firedDays[key, default: 0] += 1
        persist()
        let chat = services.memberChat
        Task { await chat(roomID) }
    }
}
