import Foundation

public enum CommandDeliverySubmission: Equatable {
    case delivered
    case previewChanged(CommandDeliveryPlan)
    case failed(CommandRoomIssue)
}

/// Takes a room's work out of the command room: hands its branch back to the owner's
/// repository, or turns its WIP area into a project. One at a time per room.
@MainActor
final class CommandRoomHandover {
    /// Called when a room starts or finishes being handed over.
    var onBusyChange: (() -> Void)?
    private let records: CommandRoomRecords
    private let engines: CommandRoomEngines
    private let worktree: CommandWorktree
    private let dataFolder: URL
    private let delivery: CommandRoomDelivery
    /// Puts the retired WIP area aside; nil means the Trash.
    private let moveAside: (@Sendable (URL) throws -> Void)?
    private let prepareProject: (String, String, [MemberID]) -> ProjectFlowDraft?
    private let selectProject: (UUID) -> Void
    private let notify: @MainActor (CommandNotice) -> Void
    /// Cancellation for each room's in-progress delivery or upgrade.
    private var operations: [UUID: () -> Void] = [:]

    init(records: CommandRoomRecords, engines: CommandRoomEngines, worktree: CommandWorktree, dataFolder: URL,
         delivery: CommandRoomDelivery, moveAside: (@Sendable (URL) throws -> Void)?,
         prepareProject: @escaping (String, String, [MemberID]) -> ProjectFlowDraft?,
         selectProject: @escaping (UUID) -> Void, notify: @escaping @MainActor (CommandNotice) -> Void) {
        self.records = records
        self.engines = engines
        self.worktree = worktree
        self.dataFolder = dataFolder
        self.delivery = delivery
        self.moveAside = moveAside
        self.prepareProject = prepareProject
        self.selectProject = selectProject
        self.notify = notify
    }

    private var english: Bool { records.language == .english }

    var anyBusy: Bool { !operations.isEmpty }
    func isBusy(_ id: UUID) -> Bool { operations[id] != nil }
    func stop(_ id: UUID) { operations[id]?() }
    func stopAll() { operations.values.forEach { $0() } }

    // MARK: Handing the branch back

    private struct CheckpointFailure: Error { let issue: CommandRoomIssue }

    /// The branch can go back to the owner: the room made one, did not become a
    /// project (whose folder is the WIP area), and an earlier delivery did not finish.
    func canDeliver(_ id: UUID) -> Bool {
        guard !isBusy(id), let room = records.room(id), room.head != nil, !room.branch.isEmpty, room.project == nil else { return false }
        guard let done = room.delivery else { return true }
        return room.isRetryingRecycle || (!done.retired && !done.pushed)
    }

    /// What handing the branch back would deliver, for the owner to review.
    func plan(_ id: UUID) async -> Result<CommandDeliveryPlan, Error> {
        guard !isBusy(id) else { return .failure(CommandDeliveryError.busy) }
        guard canDeliver(id), let room = records.room(id), let workspace = RoomWorkspace(room: room, dataFolder: dataFolder) else {
            return .failure(CommandDeliveryError.notStarted)
        }
        do { return .success(try await delivery.preview(for: room, workspace: workspace)) }
        catch { return .failure(error) }
    }

    func pullRequestBody(_ id: UUID, plan: CommandDeliveryPlan) -> String {
        CommandRoomDelivery.pullRequestBody(goal: records.room(id)?.goal ?? "", commits: plan.commits, english: english)
    }

    /// Stops the room, hands its branch back to the owner's repository, and
    /// pushes / opens the pull request / retires the WIP area as the owner chose.
    func deliver(_ id: UUID, approved: CommandDeliveryPlan, push: Bool, openPullRequest: Bool, title: String, body: String) async -> CommandDeliverySubmission {
        guard !isBusy(id) else { return .failed(records.issue(.delivery(.busy))) }
        guard canDeliver(id), let engine = engines.open(id), let workspace = engine.workspace else {
            return .failed(records.issue(.delivery(.notStarted)))
        }
        let operation = Task { @MainActor in
            await engine.stopForDelivery()
            try Task.checkCancellation()
            #if os(Windows)
            // Draining may have changed the room. Save that exact state before
            // touching Git, retaining the refusal even if another room saves.
            guard records.checkpoint() else {
                throw CheckpointFailure(issue: records.lastError ?? records.issue(.storageUnavailable))
            }
            #endif
            return try await delivery.deliver(engine.room, workspace: workspace, approved: approved,
                                              push: push, openPullRequest: openPullRequest,
                                              title: title, body: body, english: english, moveAside: moveAside)
        }
        operations[id] = { operation.cancel() }
        onBusyChange?()
        defer { operations[id] = nil; onBusyChange?() }
        records.clearError()
        do {
            let outcome = try await operation.value
            if approved.cleanupOnly {
                engine.recycled(outcome, gitDataOnly: approved.gitDataOnly)
            } else {
                engine.delivered(outcome)
                notify(CommandNotice(kind: .handedBack(branch: outcome.branch, pullRequestURL: outcome.pullRequestURL),
                                     language: records.language))
            }
            records.saveNow()
            return .delivered
        } catch let failure as CheckpointFailure {
            return .failed(failure.issue)
        } catch is CancellationError {
            records.saveNow()
            return .failed(records.fail(.deliveryStopped))
        } catch CommandDeliveryError.planChanged {
            records.saveNow()
            do { return .previewChanged(try await delivery.plan(for: engine.room, workspace: workspace)) }
            catch { return .failed(records.fail(.operationFailed(detail: error.localizedDescription))) }
        } catch {
            #if os(Windows)
            let notices = approved.cleanupOnly ? engine.recordRecycleFailure(error, in: workspace, english: english)
                                               : retirementNotices(error, english: english)
            if let notices {
                records.saveNow()
                return .failed(records.fail(.operationFailed(detail: notices.joined(separator: "\n"))))
            }
            #endif
            records.saveNow()
            return .failed(records.fail(.operationFailed(detail: error.localizedDescription)))
        }
    }

    // MARK: Becoming a project

    /// Members a project made from this room would have: its members and its commander.
    func projectMembers(_ id: UUID) -> [MemberID] {
        guard let room = records.room(id) else { return [] }
        let wanted = Set(room.members + [room.commander])
        return records.state.enabledMemberIDs.filter(wanted.contains)
    }

    func canUpgrade(_ id: UUID) -> Bool {
        guard !isBusy(id), let room = records.room(id) else { return false }
        return room.head != nil && !room.branch.isEmpty && room.project == nil && room.delivery?.retired != true && projectMembers(id).count >= 2
    }

    /// Ends the room and opens a project on its WIP area, which then goes
    /// through the project's own steps from the discussion on.
    func upgradeToProject(_ id: UUID) async {
        guard canUpgrade(id), records.checkStorage(), let engine = engines.open(id), let workspace = engine.workspace else { return }
        records.clearError()
        let members = projectMembers(id)
        // Preparing the values only validates inputs. Neither project record exists yet.
        guard let draft = prepareProject(engine.room.title, workspace.work.path, members) else {
            records.fail(.upgradeRefused)
            return
        }
        let operation = Task { @MainActor in
            await engine.stopForDelivery()
            try Task.checkCancellation()
            try await worktree.verifyLink(workspace)
            try Task.checkCancellation()
            guard engines[id] === engine, projectMembers(id) == members,
                  let index = records.rooms.firstIndex(where: { $0.id == id }) else {
                records.fail(.upgradeChanged)
                return
            }
            var next = records.archive
            next.rooms.append(draft.room)
            next.projectFlows.insert(draft.flow, at: 0)
            next.commandRooms.rooms[index] = engine.upgradedRecord(to: draft.flow.id, title: draft.flow.title)
            try records.state.saveArchive(next)
            engines.close(id)
            records.archive = next
            selectProject(draft.flow.id)
        }
        operations[id] = { operation.cancel() }
        onBusyChange?()
        defer { operations[id] = nil; onBusyChange?() }
        do {
            try await operation.value
        } catch is CancellationError {
            records.fail(.upgradeStopped)
        } catch {
            records.fail(.upgradeFailed(detail: error.localizedDescription))
        }
    }
}
