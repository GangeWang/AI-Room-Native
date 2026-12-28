import AIROOMCore
import Foundation

/// One prompt per open page. The client only echoes a ticket. The journal's
/// revision, destination and authorization to restore stay with the coordinator.
@MainActor
final class ProjectWritePanel {
    struct Content: Encodable, Equatable {
        let project: UUID, ticket: UUID, checking: Bool
        let number: Int?, journal: String?, paths: [String]
        let canRecover: Bool, canFinishManually: Bool, cleanupOnly: Bool
        let manualAction: String?
        let problem: String?
    }

    private struct Which: Decodable { let project: UUID, ticket: UUID }
    private struct Decision: Decodable { let project: UUID, ticket: UUID, confirmed: Bool }

    /// The main actor only reads the journal. Hash one tree at a time and skip
    /// checks for pages that closed before their turn.
    private actor Reader {
        func verify(_ check: ProjectWriteCheck) -> ProjectWriteNotice? {
            Task.isCancelled ? nil : check.verifiedNotice()
        }
    }

    private final class Request {
        let project: UUID, check: ProjectWriteCheck
        var ticket = UUID()
        let problem: String?
        var job: Task<Void, Never>?
        var notice: ProjectWriteNotice?

        init(_ project: UUID, _ check: ProjectWriteCheck, problem: String?) {
            self.project = project
            self.check = check
            self.problem = problem
        }

        // This gate is shared by rendering and execution. A verified completed
        // write offers both keeping and rolling back the written versions.
        var manual: Bool {
            guard let notice, notice.canFinishManually else { return false }
            return notice.canRecordCompletedWrite || !notice.canRecover || problem != nil
        }

        private var manualAction: String? {
            guard let notice else { return nil }
            switch notice.manualAction {
            case .compareFirstWrite: return "compareFirstWrite"
            case .updateReceipt: return "updateReceipt"
            case .archiveOnly: return "archiveOnly"
            }
        }

        var content: Content {
            Content(project: project, ticket: ticket, checking: notice == nil, number: notice?.roundNumber,
                    journal: notice?.journal.path, paths: notice?.paths ?? [], canRecover: notice?.canRecover == true,
                    canFinishManually: manual, cleanupOnly: notice?.cleanupOnly == true,
                    manualAction: manualAction, problem: problem)
        }
    }

    private let door: ProjectDoor
    private let coordinator: ProjectFlowCoordinator
    private let reader = Reader()
    private var requests = [String: Request]()
    private var changed: () -> Void = {}

    init(door: ProjectDoor, coordinator: ProjectFlowCoordinator) {
        self.door = door
        self.coordinator = coordinator
    }

    func close(_ key: String) {
        requests.removeValue(forKey: key)?.job?.cancel()
    }

    /// Equal checks include the physical journal, its bytes and the round's
    /// eligibility. Unrelated changes in the workstation need no new tree scan.
    func content(_ id: UUID?, key: String) -> Content? {
        guard let id, let check = coordinator.writeCheck(id) else { close(key); return nil }
        if requests[key]?.check != check { begin(id, key: key, check: check) }
        return requests[key]?.content
    }

    private func begin(_ id: UUID, key: String, check: ProjectWriteCheck, problem: String? = nil) {
        close(key)
        let request = Request(id, check, problem: problem)
        requests[key] = request
        request.job = Task { [weak self, weak request, reader] in
            guard let result = await reader.verify(check), !Task.isCancelled,
                  let self, let request, requests[key] === request else { return }
            // A checking page has not shown the evidence yet. Its ticket cannot approve the result.
            request.ticket = UUID()
            request.notice = result
            changed()
        }
    }

    func add(to commands: HostCommands, changed: @escaping () -> Void) {
        self.changed = changed
        commands.on("projects.checkWrite") { [self] (with: Which) in
            guard let key = requests.first(where: { $0.value.project == with.project && $0.value.ticket == with.ticket })?.key
            else { throw door.refusal(.writeChanged) }
            close(key)
            changed()
        }
        commands.on("projects.recoverWrite") { [self] (with: Decision) in try resolve(with, manual: false) }
        commands.on("projects.finishManualWrite") { [self] (with: Decision) in try resolve(with, manual: true) }
    }

    private func resolve(_ decision: Decision, manual: Bool) throws {
        guard decision.confirmed else { throw HostError.badCall }
        _ = try door.idle(decision.project)
        guard !door.host.roomRunning else { throw door.refusal(.talking) }
        guard let request = requests.values.first(where: { $0.ticket == decision.ticket && $0.project == decision.project }),
              let seen = request.notice, manual ? request.manual : seen.canRecover else { throw door.refusal(.writeChanged) }

        // Spend all confirmations for this project, including another tab's.
        // The coordinator rechecks both the journal and snapshots before acting.
        let keys = requests.compactMap { $0.value.project == decision.project ? $0.key : nil }
        keys.forEach(close)
        defer { changed() }
        guard coordinator.writeCheck(decision.project) == request.check else { throw door.refusal(.writeChanged) }
        do {
            if manual { try coordinator.finishManualWrite(seen) }
            else { try coordinator.recoverWrite(seen) }
        } catch {
            let problem = door.words.projectFailure(error)
            // Restoring the files can change the record to cleanup-only before
            // moving the snapshots fails. Show the first failure on that record.
            if let after = coordinator.writeCheck(decision.project) {
                for key in keys { begin(decision.project, key: key, check: after, problem: problem) }
            }
            throw HostError("failed", problem)
        }
    }
}
