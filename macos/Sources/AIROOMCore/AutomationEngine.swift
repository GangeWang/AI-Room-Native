import Foundation

/// Everything schedules and idle chat use from outside, passed in so tests can use stand-ins.
public struct AutomationServices {
    /// The lounge room in front now; new schedules and idle chat go there.
    public var activeRoomID: @MainActor () -> UUID?
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// Posts a message to a room and lets the members answer; false when the room did not take it.
    public var post: @MainActor (_ roomID: UUID, _ text: String, _ target: MemberID?, _ displayName: String) -> Bool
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

    public init(activeRoomID: @escaping @MainActor () -> UUID?, activity: ActivityState,
                post: @escaping @MainActor (UUID, String, MemberID?, String) -> Bool,
                enqueueLive: @escaping @MainActor (UUID, String) -> Bool,
                memberChat: @escaping @MainActor (UUID) async -> Void,
                quotaExhausted: @escaping @MainActor (MemberID, Date) -> Bool,
                report: @escaping @MainActor (String) -> Void = { _ in },
                notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.activeRoomID = activeRoomID
        self.activity = activity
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
public final class AutomationEngine: SavedStateBacked {
    let state: any SavedStateHolding
    private let services: AutomationServices
    private var scheduleTimer: Task<Void, Never>?

    // Only remember observations for this particular occurrence. After a restart
    // there is no evidence that a skipped run was caused by sleep or by the room.
    private enum Delay { case busy, refused, live }
    private struct Waiting {
        let due: Date
        var reason: Delay
        var reported = false
    }
    private var delays: [UUID: Waiting] = [:]

    private func waiting(_ item: ScheduledActivity, at now: Date, because reason: Delay) {
        let date: Date?
        switch item.kind {
        case .once: date = item.onceAt
        case .interval: date = item.nextAt
        case .daily: date = Calendar.current.startOfDay(for: now)
        }
        guard let date else { return }
        var delay = delays[item.id].flatMap { $0.due == date ? $0 : nil } ?? Waiting(due: date, reason: reason)
        delay.reason = reason
        if reason == .refused && !delay.reported {
            delay.reported = true
            services.report(archive.settings.language == .english
                ? "The room did not accept “\(item.name)”. Check that a participant is enabled."
                : "房間未接收排程「\(item.name)」，請確認有成員可回覆。")
        }
        delays[item.id] = delay
    }

    private func missedReason(_ item: ScheduledActivity) -> String {
        let english = archive.settings.language == .english
        guard let delay = delays[item.id], item.action == .roomMessage, item.kind != .daily,
              delay.due == (item.kind == .once ? item.onceAt : item.nextAt) else {
            return english ? "The grace period expired. This run was skipped." : "已超過排程寬限時間，這次跳過，不會補發。"
        }
        switch delay.reason {
        case .busy:
            return english ? "The room was busy. The delivery window expired." : "房間忙碌，寬限時間內未能送出，這次跳過。"
        case .refused:
            return english ? "The room did not accept the message before the deadline." : "房間未在寬限時間內接收訊息，這次跳過。"
        case .live:
            return english ? "The live room did not accept the message before the deadline." : "直播房間未在寬限時間內接收訊息，這次跳過。"
        }
    }

    public init(state: any SavedStateHolding, services: AutomationServices) {
        self.state = state
        self.services = services
    }

    deinit {
        scheduleTimer?.cancel()
    }

    private var roomRunning: Bool { services.activity.roomRunning }
    private var liveActive: Bool { services.activity.liveActive }

    public func configureDailyOpening(enabled: Bool) {
        guard state.canEdit else { return }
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

    /// Return true only after accepting the form. An edit must still point at an existing item.
    @discardableResult
    public func saveSchedule(id: UUID? = nil, name: String, text: String, kind: ScheduleKind = .daily, hour: Int, minute: Int,
                      onceAt: Date? = nil, intervalMinutes: Int = 60, action: ScheduleAction, target: MemberID?) -> Bool {
        guard state.storageAvailable else {
            services.report(state.canEdit ? t("目前只在記憶體中編輯，無法建立或修改排程。") : t("存檔暫時無法使用，無法變更排程。"))
            return false
        }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (0...23).contains(hour), (0...59).contains(minute),
              !label.isEmpty, !message.isEmpty, message.count <= 8_000 else {
            services.report(t("請填寫有效的排程名稱、時間與內容（最多 8000 字）。"))
            return false
        }
        if kind == .once, (onceAt ?? .distantPast) <= .now {
            services.report(t("一次性排程要選未來的時間。"))
            return false
        }
        do { try PrivacyGuard.validatePrompt(message) }
        catch { services.report(error.localizedDescription); return false }
        let existing = id.flatMap { id in archive.schedules.firstIndex(where: { $0.id == id }) }
        guard id == nil || existing != nil else {
            services.report(t("找不到原排程，請重新選取。"))
            return false
        }
        var item = ScheduledActivity(id: existing.map { archive.schedules[$0].id } ?? UUID(), name: label, action: action, text: message,
            hour: hour, minute: minute, enabled: existing.map { archive.schedules[$0].enabled } ?? true,
            roomID: existing.flatMap { archive.schedules[$0].roomID } ?? services.activeRoomID(), target: target,
            kind: kind, onceAt: kind == .once ? onceAt : nil, intervalMinutes: intervalMinutes)
        if kind == .interval { item.nextAt = Date.now.addingTimeInterval(TimeInterval(item.intervalMinutes * 60)) }
        if kind == .once { item.enabled = true }
        var next = archive
        if let existing { next.schedules[existing] = item } else { next.schedules.append(item) }
        return commitScheduleChange(next, id: item.id)
    }

    /// Keep the previous occurrence (including its retry state) if the write fails.
    private func commitScheduleChange(_ next: SavedState, id: UUID) -> Bool {
        if state.storageAvailable, let store = state.persistence {
            do { try store.save(next) }
            catch {
                services.report("\(t("排程未儲存")) · \(error.localizedDescription)")
                return false
            }
        }
        delays[id] = nil
        archive = next
        if state.persistence == nil && state.storageAvailable { persist() }
        return true
    }

    /// Records a trigger and moves the schedule on.
    private func finishSchedule(_ index: Int, _ outcome: ScheduleRun.Outcome, _ reason: String, now: Date) {
        let item = archive.schedules[index]
        delays[item.id] = nil
        archive.scheduleRuns.append(ScheduleRun(scheduleID: item.id, name: item.name, at: now, outcome: outcome, reason: reason))
        archive.scheduleRuns = Array(archive.scheduleRuns.suffix(40))
        LocalAutomation.advance(&archive.schedules[index], now: now)
        persist()
    }

    public func setSchedulesPaused(_ paused: Bool) {
        guard state.canEdit else { return }
        archive.schedulesPaused = paused
        persist()
    }

    public func setSchedule(id: UUID, enabled: Bool) {
        guard state.canEdit, let index = archive.schedules.firstIndex(where: { $0.id == id }) else { return }
        delays[id] = nil
        archive.schedules[index].enabled = enabled
        // Switching an interval back on counts from now, so nothing missed while off fires at once.
        if enabled, archive.schedules[index].kind == .interval {
            archive.schedules[index].nextAt = Date.now.addingTimeInterval(TimeInterval(archive.schedules[index].intervalMinutes * 60))
        }
        persist()
    }

    @discardableResult
    public func deleteSchedule(id: UUID) -> Bool {
        guard state.canEdit, let index = archive.schedules.firstIndex(where: { $0.id == id }) else { return false }
        var next = archive
        next.schedules.remove(at: index)
        return commitScheduleChange(next, id: id)
    }

    public func configureIdleChat(enabled: Bool, intervalMinutes: Int, dailyLimit: Int) {
        guard state.canEdit, !liveActive else { return }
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
                finishSchedule(idx, .skipped, missedReason(item), now: now)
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
                // A busy room, or one that turns the message away (no member to answer), keeps the
                // trigger waiting; past the grace period it counts as missed.
                if roomRunning { waiting(item, at: now, because: .busy); continue }
                if liveActive {
                    // During a live show a scheduled message becomes a viewer-like
                    // prompt; it does not spawn a competing CLI process.
                    guard services.enqueueLive(roomID, item.text) else { waiting(item, at: now, because: .live); continue }
                } else {
                    guard services.post(roomID, item.text, item.target, "定時任務") else { waiting(item, at: now, because: .refused); continue }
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
