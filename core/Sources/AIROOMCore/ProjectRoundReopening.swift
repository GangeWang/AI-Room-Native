import AIROOMFiles
import Foundation

/// Evidence of the contents named in a modification-only round report. The
/// editable copy is deliberately absent from exported project data.
struct ReportedEdits: Codable, Equatable, Sendable {
    let digest: Data

    init(from decoder: Decoder) throws {
        // Missing or unreadable evidence can never count as a match. Keep the
        // project itself readable so its owner can still choose how to proceed.
        digest = (try? decoder.singleValueContainer().decode(Data.self)) ?? Data()
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        try box.encode(digest)
    }

    static func applies(to changes: [FileChange]) -> Bool {
        !changes.isEmpty && changes.allSatisfy { $0.kind == .modified }
    }

    /// Use the same inventory as the copy operation. Never turn a path from
    /// an imported report into a file read without matching an admitted name.
    init(_ changes: [FileChange], in folder: URL, staging: WorkspaceStaging, original: Bool) throws {
        guard Self.applies(to: changes), changes.count <= staging.maximumFiles else { throw WorkspaceError.invalidPhase }
        let names = try staging.inventory(folder, ignoreSensitive: original)
        let root = try workspaceIO { try WorkspaceRoot(folder) }
        let result = ContentHash.sha256Stream()
        var remaining = staging.maximumBytes
        for change in changes.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
            let path = change.path
            result.update(ContentHash.sha256(Data(path.utf8)))
            guard let i = names.index(forKey: path), names[i].key.utf8.elementsEqual(path.utf8) else {
                guard original else { throw WorkspaceError.missing(path) }
                result.update(Data([0]))
                continue
            }
            let file = ContentHash.sha256Stream()
            var offset = 0
            while true {
                let chunk = try workspaceIO { try root.read(path, offset: offset, count: 256 * 1024) }
                if chunk.isEmpty { break }
                remaining -= Int64(chunk.count)
                guard remaining >= 0 else { throw WorkspaceError.invalidPhase }
                file.update(chunk)
                offset += chunk.count
            }
            result.update(Data([1]))
            result.update(file.finalize())
        }
        digest = result.finalize()
    }
}

/// The response applies only to this project, report, action, and observed
/// contents. The host keeps the evidence, not the desktop client.
public struct MissingRoundCopy: Equatable {
    public enum Action: String, Decodable { case revise, addTask, finishTasks }
    public enum Choice: String, Decodable { case repeatTasks, useCurrentFolder }
    public struct Decision {
        fileprivate let question: MissingRoundCopy
        fileprivate let choice: Choice
    }

    public let project: UUID
    public let folder: String
    public var files: [String] { round.changes.map(\.path) }
    fileprivate let action: Action
    fileprivate let round: FlowRound
    fileprivate let tasks: [FlowTask]
    fileprivate let directory: DirectoryIdentity
    fileprivate let current: ReportedEdits

    public func choosing(_ choice: Choice) -> Decision { Decision(question: self, choice: choice) }

    /// A file may change between the assessment and the actual copy. Only
    /// commit the decision for the contents and folder the owner reviewed.
    func prepareVerifiedCopy(in staging: WorkspaceStaging, commit: () throws -> Void) throws {
        let source = URL(fileURLWithPath: folder, isDirectory: true)
        try staging.prepareForReopening(id: round.id, source: source) { work in
            let copy = try ReportedEdits(round.changes, in: work, staging: staging, original: true)
            guard copy == current, try DirectoryIdentity.read(source) == directory else {
                throw WorkspaceError.invalidPhase
            }
            try commit()
        }
    }
}

/// Only the lost, modification-only case requires a comparison beyond the
/// existing write receipts and addition/deletion checks.
struct ProjectRoundReopening {
    let flow: ProjectFlow
    let workspace: ProjectWorkspace?
    let action: MissingRoundCopy.Action

    private func assess() throws -> MissingRoundCopy? {
        guard let plan = flow.plan, let round = flow.activeRound, round.status == .awaitingAcceptance,
              ReportedEdits.applies(to: round.changes) else { return nil }
        guard let workspace else { throw WorkspaceError.invalidPhase }
        try workspace.rounds.requireNoWriteBack(round.id)
        guard !workspace.hasWholeRound(round.id) else { return nil }
        let folder = URL(fileURLWithPath: flow.folder, isDirectory: true)
        guard let directory = try DirectoryIdentity.read(folder) else { throw WorkspaceError.missing(flow.folder) }
        let current = try ReportedEdits(round.changes, in: folder, staging: workspace.rounds, original: true)
        return MissingRoundCopy(project: flow.id, folder: flow.folder, action: action, round: round, tasks: plan.tasks(in: round),
                                directory: directory, current: current)
    }

    func question() throws -> MissingRoundCopy? {
        guard action != .finishTasks || flow.awaitsWithOpenTasks else { return nil }
        guard let review = try assess(), review.current != review.round.reportedEdits else { return nil }
        return review
    }

    func reopen(_ decision: MissingRoundCopy.Decision?, commit: (_ keepCompletedTasks: Bool) throws -> Void) throws {
        guard let round = flow.activeRound, round.status == .awaitingAcceptance else { throw WorkspaceError.invalidPhase }
        // A writable state holder can record an opinion without a file store.
        // It cannot vouch for even one changed file or consume a file decision.
        guard let workspace else {
            guard round.changes.isEmpty, decision == nil else { throw WorkspaceError.invalidPhase }
            return try commit(true)
        }
        guard let review = try assess() else {
            guard decision == nil else { throw WorkspaceError.invalidPhase }
            return try commit(workspace.reopenRound(round.id, original: flow.folder, reported: round.changes))
        }
        if let decision {
            guard decision.question == review, decision.question.folder.utf8.elementsEqual(review.folder.utf8),
                  review.current != round.reportedEdits else { throw WorkspaceError.invalidPhase }
            // Leave the copy missing until the request to repeat is durable.
            if decision.choice == .repeatTasks { return try commit(false) }
        } else if review.current != round.reportedEdits {
            throw WorkspaceError.missing(workspace.rounds.workingDirectory(round.id).path)
        }
        try review.prepareVerifiedCopy(in: workspace.rounds) { try commit(true) }
    }
}
