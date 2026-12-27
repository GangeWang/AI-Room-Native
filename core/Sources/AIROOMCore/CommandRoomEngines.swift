import Foundation

/// A running engine for each room the owner has started or continued since launch. It supplies
/// them with members, settings and quota, and saves what they change.
@MainActor
final class CommandRoomEngines {
    typealias MakeCommander = (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession

    /// Called after an engine changed its room, before that is saved.
    var onRoomChange: (() -> Void)?
    /// Locks are live UI state. Do not change the room or queue a save.
    var onLocksChange: (() -> Void)?
    private let records: CommandRoomRecords
    private let quotaWaits: CommandQuotaWaits
    private let runner: any CLITaskRunning
    private let worktree: CommandWorktree
    private let dataFolder: URL
    private let socketFolder: URL
    private let toolExecutable: () -> URL?
    private let makeCommander: MakeCommander
    private let notify: @MainActor (CommandNotice) -> Void
    private var engines: [UUID: CommandRoomEngine] = [:]

    init(records: CommandRoomRecords, quotaWaits: CommandQuotaWaits, runner: any CLITaskRunning, worktree: CommandWorktree,
         dataFolder: URL, socketFolder: URL, toolExecutable: @escaping () -> URL?, makeCommander: @escaping MakeCommander,
         notify: @escaping @MainActor (CommandNotice) -> Void) {
        self.records = records
        self.quotaWaits = quotaWaits
        self.runner = runner
        self.worktree = worktree
        self.dataFolder = dataFolder
        self.socketFolder = socketFolder
        self.toolExecutable = toolExecutable
        self.makeCommander = makeCommander
        self.notify = notify
    }

    /// The room's engine, if it already has one.
    subscript(_ id: UUID) -> CommandRoomEngine? { engines[id] }

    var anyWorking: Bool { engines.keys.contains(where: isWorking) }
    func isWorking(_ id: UUID) -> Bool {
        guard let engine = engines[id] else { return false }
        return engine.isSettling || engine.room.status == .running || engine.hasCommander
    }

    /// The room's engine, made when it has none; nil when there is no such room.
    func open(_ id: UUID) -> CommandRoomEngine? {
        if let engine = engines[id] { return engine }
        guard let room = records.room(id) else { return nil }
        let engine = CommandRoomEngine(room: room, services: services())
        engine.onPublication = { [weak self] change in
            switch change {
            case .room(let record): self?.save(record)
            case .locks: self?.onLocksChange?()
            }
        }
        engine.onNotice = { [weak self] notice in self?.notify(notice) }
        engines[id] = engine
        return engine
    }

    /// Forgets the room's engine; what it still does no longer changes the saved room.
    func close(_ id: UUID) {
        guard let engine = engines[id] else { return }
        engine.onPublication = nil
        engine.onNotice = nil
        engines.removeValue(forKey: id)
    }

    func stopAll() { engines.values.forEach { $0.stopAll() } }

    /// Stops every engine without saving what stopping changes, and forgets them.
    func discardAll() {
        for engine in engines.values {
            engine.onPublication = nil
            engine.onNotice = nil
            engine.stopAll()
        }
        engines.removeAll()
    }

    private func save(_ room: CommandRoom) {
        guard records.update(room) else { return }
        onRoomChange?()
        records.scheduleSave()
    }

    private func services() -> CommandRoomServices {
        CommandRoomServices(
            runner: runner, worktree: worktree, dataFolder: dataFolder, socketFolder: socketFolder,
            toolExecutable: toolExecutable,
            settings: { [weak records] in records?.archive.settings ?? NativeSettings() },
            executor: { [weak records] in records?.state.executor(of: $0) ?? .claude },
            memberName: { [weak records] in records?.archive.memberName($0) ?? $0.rawValue },
            persona: { [weak records] member in
                guard let records else { return "" }
                return MemberPersona.workPersona(for: member, in: records.archive)
            },
            unavailable: { [weak quotaWaits] in quotaWaits?.refreshAvailability($0) },
            quotaFailure: { [weak quotaWaits] member, executor, message in
                quotaWaits?.record(member, executor: executor, message: message)
            },
            makeCommander: makeCommander)
    }
}
