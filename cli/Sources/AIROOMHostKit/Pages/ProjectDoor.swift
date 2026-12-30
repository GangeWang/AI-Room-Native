import AIROOMCore
import AIROOMIdentity
import Foundation

/// What every project call checks first. The core ignores a call that does not fit the moment;
/// the client would take that for success, so here it is refused with a reason.
@MainActor
struct ProjectDoor {
    struct Which: Decodable { let project: UUID }

    enum Refusal: String {
        case noSuchProject, noSuchMember, noSuchTask, noSuchFile, otherStep, running, talking, notRunning, notTalking, onAir
        case pendingWrite, writeChanged, writingChanged, handoffChanged, handoffUnavailable
        case nothingWritten, noOneNamed, leadIsRuling, nothingToHandOver, alreadyChecking, filesChanged, notCarriedOut
    }

    let host: WorkstationHost
    let reports: HostReports
    let reopening = ProjectReopeningPrompt()
    var words: HostWords { HostWords(host) }

    func refusal(_ why: Refusal) -> HostError { HostError(why.rawValue, words.projectRefusal(why)) }

    func flow(_ id: UUID) throws -> ProjectFlow {
        guard let flow = host.archive.projectFlows.first(where: { $0.id == id }) else { throw refusal(.noSuchProject) }
        return flow
    }

    func member(_ agent: MemberID, of flow: ProjectFlow) throws {
        guard flow.members.contains(agent) else { throw refusal(.noSuchMember) }
    }

    func task(_ id: UUID, of flow: ProjectFlow) throws -> FlowTask {
        guard let task = flow.plan?.tasks.first(where: { $0.id == id }) else { throw refusal(.noSuchTask) }
        return task
    }

    /// A project that can be changed and is not being worked on. Only one runs at a time.
    func idle(_ id: UUID) throws -> ProjectFlow {
        let flow = try flow(id)
        try host.mustBePersistent()
        guard !host.activity.flowRunning else { throw refusal(.running) }
        return flow
    }

    func requireClearWrite(_ id: UUID) throws {
        if host.projectFlow.hasPendingWrite(id) { throw refusal(.pendingWrite) }
    }

    /// Besides that, nobody is talking: the owner's next step waits for the discussion to end.
    func quiet(_ id: UUID) throws -> ProjectFlow {
        let flow = try idle(id)
        guard !host.roomRunning else { throw refusal(.talking) }
        try requireClearWrite(id)
        return flow
    }

    /// Trimmed, and not empty.
    func written(_ text: String) throws -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw refusal(.nothingWritten) }
        return value
    }

    /// Runs one of the core's project actions. Whatever it reports meanwhile is a reason why it did not happen.
    func carryOut(_ body: () -> Void) throws {
        let words = words
        let problems = reports.during(body) { report -> String? in
            switch report {
            // An empty report only clears the last one.
            case .project(let report): report.map(words.project) ?? ""
            case .legacyProject(let report): words.olderProject(report)
            case .room(let report): words.projectRoom(report)
            default: nil
            }
        }.filter { !$0.isEmpty }
        guard problems.isEmpty else { throw HostError("failed", problems.joined(separator: "\n")) }
    }
}
