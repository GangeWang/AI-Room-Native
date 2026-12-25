import AIROOMCore
import AIROOMIdentity
import Foundation

/// Records of the earlier project page: one task that Codex carries out in a copy, with a short
/// discussion before it. They keep their own engine, and everything it can do.
@MainActor
final class OlderProjects {
    private let door: ProjectDoor
    private var host: WorkstationHost { door.host }
    private var seen: (project: UUID, phase: ProjectPhase, storage: StorageStatus, changes: [FileChange])?

    init(door: ProjectDoor) { self.door = door }

    struct Row: Encodable, Equatable, Identifiable { let id: UUID, title: String, phase: String }
    struct Project: Encodable, Equatable {
        let id: UUID, title: String, folder: String
        /// draft, executing, reviewing, accepted, rejected or failed.
        let phase: String, phaseName: String
        let task: String, canEditTask: Bool, report: String, review: String
        let files: [FileChange], count: Int
    }
    struct Workflow: Encodable, Equatable {
        struct Person: Encodable, Equatable { let id: MemberID, name: String }
        struct Said: Encodable, Equatable { let id: UUID, name: String, body: String }
        /// discussion, leader, proposal, execution, review or completed.
        let step: String, stepIndex: Int
        let participants: [Person], leader: String?, proposal: String, wasRejected: Bool
        /// The last twelve.
        let discussion: [Said]
    }
    private struct New: Decodable { let title: String, folder: String }
    private struct Created: Encodable { let id: UUID }
    private struct Text: Decodable { let project: UUID, text: String }
    private struct Kept: Encodable { let text: String }
    private struct Lead: Decodable { let project: UUID, member: MemberID }
    private struct Accept: Decodable { let project: UUID, files: [FileChange] }
    private struct File: Decodable { let project: UUID, path: String }

    // MARK: What is shown

    func content(_ id: UUID?) -> ViewContent {
        let words = door.words, records = host.archive.projects
        let record = records.first { $0.id == id } ?? records.first
        return ViewContent(values: [
            "canRun": host.storage.canPersist, "canEdit": host.storage.canEdit, "isRunning": host.activity.projectBusy,
            "steps": TeamProjectStep.allCases.map(words.projectLabels.legacyStep),
            "older": record.map(project), "workflow": record.flatMap { host.legacyProjects.workflow(for: $0.id) }.map(workflow)
        ], lists: ["olderProjects": ViewContent.list(records.map { Row(id: $0.id, title: $0.title, phase: words.olderPhase($0.phase)) })])
    }

    private func project(_ record: ProjectRecord) -> Project {
        let words = door.words, hasCopy = [.reviewing, .accepted, .rejected].contains(record.phase)
        let step = host.legacyProjects.workflow(for: record.id)?.step
        let files = hasCopy ? changes(record) : []
        return Project(id: record.id, title: record.title, folder: record.originalFolder, phase: record.phase.rawValue, phaseName: words.olderPhase(record.phase),
                       task: record.task, canEditTask: host.storage.canEdit && record.phase == .draft && (step == nil || step == .discussion),
                       report: words.projects.legacyReport(record), review: record.reviewNotes.map(words.projects.legacyReview) ?? "",
                       files: Array(files.prefix(100)), count: files.count)
    }

    private func workflow(_ flow: TeamProjectWorkflow) -> Workflow {
        let words = door.words
        return Workflow(step: flow.step.rawValue, stepIndex: TeamProjectStep.allCases.firstIndex(of: flow.step) ?? 0,
                        participants: flow.participants.map { .init(id: $0, name: host.archive.memberName($0)) }, leader: flow.leader.map(host.archive.memberName),
                        proposal: flow.proposal, wasRejected: flow.reviewRejected,
                        discussion: flow.discussion.suffix(12).map {
                            .init(id: $0.id, name: words.projectSpeaker($0), body: words.projectReply($0))
                        })
    }

    /// Comparing two folders takes a while and the view is worked out many times a second.
    private func changes(_ record: ProjectRecord) -> [FileChange] {
        if seen?.project != record.id || seen?.phase != record.phase || seen?.storage != host.storage {
            seen = (record.id, record.phase, host.storage, (try? host.legacyProjects.projectChanges(id: record.id)) ?? [])
        }
        return seen?.changes ?? []
    }

    // MARK: What the owner does

    func add(to commands: HostCommands) {
        let engine = host.legacyProjects
        commands.onAsk("projects.older.create") { [self] (with: New) in
            try host.mustBePersistent()
            var isDone = false
            try door.carryOut { isDone = engine.addProject(title: with.title, folder: with.folder, task: "") }
            guard isDone, let id = host.archive.projects.first?.id else { throw door.refusal(.notCarriedOut) }
            return Created(id: id)
        }
        commands.onAsk("projects.older.setTask") { [self] (with: Text) in
            let record = try record(with.project)
            try host.mustBeEditable()
            guard project(record).canEditTask else { throw door.refusal(.otherStep) }
            engine.updateProjectTask(id: record.id, task: with.text)
            return Kept(text: try self.record(record.id).task)
        }
        commands.on("projects.older.discuss") { [self] (with: Text) in
            let record = try at([.discussion], idle(with.project))
            let text = try door.written(with.text)
            var isDone = false
            try door.carryOut { isDone = engine.discussProject(id: record.id, request: text) }
            guard isDone else { throw HostError("tooLong", door.words.olderDiscussionLimit) }
        }
        commands.on("projects.older.chooseLead") { [self] (with: Lead) in
            let record = try at([.discussion, .leader], idle(with.project))
            try door.carryOut { engine.chooseWorkflowLeader(id: record.id, agent: with.member) }
        }
        commands.on("projects.older.plan") { [self] (with: ProjectDoor.Which) in
            let record = try at([.leader], idle(with.project))
            try start { engine.generateWorkflowProposal(id: record.id) }
        }
        commands.on("projects.older.approve") { [self] (with: ProjectDoor.Which) in
            let record = try at([.proposal], idle(with.project))
            // The core says nothing about these two and does nothing.
            guard !record.task.allSatisfy(\.isWhitespace) else { throw HostError("failed", door.words.olderProject(.taskRequired)) }
            guard host.executor(of: record.agent) == .codex else { throw HostError("failed", door.words.olderProject(.codexRequired)) }
            try start { engine.approveWorkflowAndRun(id: record.id) }
        }
        commands.on("projects.older.run") { [self] (with: ProjectDoor.Which) in
            let record = try idle(with.project)
            guard [.draft, .rejected, .failed].contains(record.phase) else { throw door.refusal(.otherStep) }
            // One with a plan runs only after the owner agreed to it.
            if let step = engine.workflow(for: record.id)?.step, step != .execution { throw door.refusal(.otherStep) }
            try start { engine.startProject(id: record.id) }
        }
        commands.on("projects.older.stop") { [self] (_: Nothing) in
            guard engine.isRunning else { throw door.refusal(.notRunning) }
            engine.stopProject()
        }
        commands.on("projects.older.review") { [self] (with: ProjectDoor.Which) in
            let record = try reviewing(with.project)
            try start { engine.reviewProjectWithClaude(id: record.id) }
        }
        commands.onAsk("projects.older.changes") { [self] (with: ProjectDoor.Which) in try changesNow(reviewing(with.project)) }
        commands.onAsk("projects.older.preview") { [self] (with: File) in
            let record = try record(with.project)
            try host.mustBePersistent()
            let words = door.words
            do {
                let sides = try engine.projectPreview(id: record.id, path: with.path)
                return ProjectAcceptance.Sides(before: words.projects.preview(sides.before), after: words.projects.preview(sides.after))
            } catch { throw HostError("failed", words.projectFailure(error)) }
        }
        commands.on("projects.older.accept") { [self] (with: Accept) in
            let record = try reviewing(with.project)
            guard try changesNow(record) == with.files else { throw door.refusal(.filesChanged) }
            try door.carryOut { engine.acceptProject(id: record.id) }
        }
        commands.on("projects.older.reject") { [self] (with: ProjectDoor.Which) in
            engine.rejectProject(id: try reviewing(with.project).id)
        }
    }

    private func changesNow(_ record: ProjectRecord) throws -> [FileChange] {
        do { return try host.legacyProjects.projectChanges(id: record.id) }
        catch { throw HostError("failed", door.words.projectFailure(error)) }
    }

    private func record(_ id: UUID) throws -> ProjectRecord {
        guard let record = host.archive.projects.first(where: { $0.id == id }) else { throw door.refusal(.noSuchProject) }
        return record
    }

    private func idle(_ id: UUID) throws -> ProjectRecord {
        let record = try record(id)
        try host.mustBePersistent()
        guard !host.activity.projectBusy else { throw door.refusal(.running) }
        return record
    }

    private func reviewing(_ id: UUID) throws -> ProjectRecord {
        let record = try idle(id)
        guard record.phase == .reviewing else { throw door.refusal(.otherStep) }
        return record
    }

    private func at(_ steps: [TeamProjectStep], _ record: ProjectRecord) throws -> ProjectRecord {
        guard let step = host.legacyProjects.workflow(for: record.id)?.step, steps.contains(step) else { throw door.refusal(.otherStep) }
        return record
    }

    private func start(_ body: () -> Void) throws {
        try door.carryOut(body)
        guard host.activity.projectBusy else { throw door.refusal(.notCarriedOut) }
    }
}
