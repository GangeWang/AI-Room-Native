import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation
#if os(Windows)
import AIROOMFiles
#endif

/// What a member changed in a task copy: reading it, writing it back, throwing it away,
/// undoing a round, and clearing up after one of these was cut off.
@MainActor
final class DeskChanges {
    private let door: DeskDoor
    private var host: WorkstationHost { door.host }
    /// The notices the client has seen, by number. The owner agrees to one of them, and the core
    /// checks that nothing changed since.
    private var notices: [UUID: (number: Int, notice: DeskWorkspace.RecoveryNotice)] = [:]
    private var lastNumber = 0
    private var displayed: [MemberID: (number: Int, state: Failure)] = [:]

    private struct Failure: Equatable {
        let topic: UUID, folder: String, location: String, message: String, canUndo: Bool
        #if os(Windows)
        var directory: TransactionFiles.Entry?
        #endif
    }
    struct ComparisonActions: Encodable, Equatable {
        let number: Int?, copy: String, canUndo: Bool
    }
    private struct Decision: Decodable {
        let agent: MemberID, topic: UUID?, comparison: Int?
        #if os(Windows)
        let confirmation: UUID?, erase: Bool?
        #endif
    }

    init(door: DeskDoor) { self.door = door }

    struct Content: Encodable, Equatable {
        /// The first 40, as many as the page lists.
        let files: [FileChange], count: Int, canUndo: Bool
    }
    struct Recovery: Encodable, Equatable {
        let number: Int
        /// recover, inspectLegacyWriteBack, inspectLegacyUndo or inspectUnavailable.
        let action: String
        let canFinishManually: Bool
        /// The record to look at in File Explorer.
        let record: String
    }
    private struct File: Decodable { let agent: MemberID, path: String }
    #if os(Windows)
    private let deletions = ProtectedDeletions()
    private struct DiscardPrompt: Encodable { let number: UUID, message: String }
    private struct DiscardReply: Encodable {
        let discarded: Bool, notice: String?, question: DiscardPrompt?
    }
    private var pendingDiscard: (number: UUID, comparison: Int?, question: DeskEngine.DiscardQuestion)?
    private struct Apply: Decodable { let agent: MemberID, topic: UUID, confirmation: UUID? }
    #endif
    private struct Undo: Decodable { let agent: MemberID, topic: UUID, paths: Set<String> }
    private struct Finish: Decodable { let agent: MemberID, recovery: Int }
    private struct Sides: Encodable { let before: String, after: String }
    /// With `review` nothing was undone yet: the owner picks the files first.
    private struct UndoAnswer: Encodable { var notice: String?, topic: UUID?, review: [FileChange]? }

    func content(_ topic: Conversation) -> Content? {
        guard host.desk.engine.recoveryNotices[topic.id] == nil, host.desk.engine.comparisonFailures[topic.id] == nil else { return nil }
        let files = host.desk.engine.changes[topic.id] ?? []
        return Content(files: Array(files.prefix(40)), count: files.count, canUndo: host.desk.engine.undoable.contains(topic.id))
    }

    func comparisonProblem(_ topic: Conversation) -> String? {
        guard host.desk.engine.recoveryNotices[topic.id] == nil, let error = host.desk.engine.comparisonFailures[topic.id] else { return nil }
        let words = door.words
        return words.onWindows(DeskPresentation(language: words.language).comparisonFailure(error.cause))
    }

    /// A failed comparison is never a list of changes. An explicit decision
    /// can apply only to the same topic, copy and failure the owner just saw.
    func comparisonActions(_ topic: Conversation) -> ComparisonActions? {
        guard let state = failure(topic) else { displayed[topic.agent] = nil; return nil }
        #if os(Windows)
        // A missing or unidentifiable directory may still be shown or retried.
        guard state.directory?.kind == .directory else {
            displayed[topic.agent] = nil
            return ComparisonActions(number: nil, copy: state.location, canUndo: false)
        }
        #endif
        if let seen = displayed[topic.agent], seen.state == state {
            return ComparisonActions(number: seen.number, copy: state.location, canUndo: state.canUndo)
        }
        lastNumber += 1
        displayed[topic.agent] = (lastNumber, state)
        return ComparisonActions(number: lastNumber, copy: state.location, canUndo: state.canUndo)
    }

    private func failure(_ topic: Conversation) -> Failure? {
        guard !topic.workFolder.isEmpty, let message = comparisonProblem(topic),
              let issue = host.desk.engine.comparisonFailures[topic.id] else { return nil }
        var state = Failure(topic: topic.id, folder: topic.workFolder, location: issue.copy.path, message: message,
                            canUndo: host.desk.engine.undoable.contains(topic.id))
        #if os(Windows)
        // The same path and failure message can belong to a replacement copy.
        // The core can also point at a parent folder for inspection when work is missing.
        if host.desk.engine.folderURL(for: topic.agent)?.path == issue.copy.path {
            state.directory = try? TransactionFiles().entry(at: issue.copy)
        }
        #endif
        return state
    }

    func recovery(_ topic: Conversation) -> Recovery? {
        guard let notice = host.desk.engine.recoveryNotices[topic.id] else { notices[topic.id] = nil; return nil }
        if notices[topic.id]?.notice != notice {
            lastNumber += 1
            notices[topic.id] = (lastNumber, notice)
        }
        return Recovery(number: notices[topic.id]!.number, action: "\(notice.action)", canFinishManually: notice.canFinishManually,
                        record: notice.journal.path)
    }

    func add(to commands: HostCommands) {
        let engine = host.desk.engine
        commands.onAsk("desk.preview") { [self] (with: File) in
            try copy(of: with.agent)
            do {
                let sides = try engine.preview(with.agent, file: with.path)
                let words = ProjectPresentation(language: door.words.language)
                return Sides(before: words.preview(sides.before), after: words.preview(sides.after))
            } catch { throw HostError("failed", door.words.error(error)) }
        }
        commands.onAsk("desk.apply") { [self] (with: DeskDoor.Agent) in
            try copy(of: with.agent)
            return try door.carryOut { engine.applyChanges(with.agent) }
        }
        #if os(Windows)
        commands.onAsk("desk.applyReviewed") { [self] (with: Apply) in
            guard try copy(of: with.agent).id == with.topic else { throw door.refusal(.comparisonChanged) }
            return try deletions.run(with.confirmation, words: door.words) { review in
                try door.carryOut { engine.applyChanges(with.agent, review: review) }.notice
            }
        }
        commands.onAsk("desk.discardReviewed") { [self] (with: Decision) in
            try discard(with)
        }
        #endif
        commands.onAsk("desk.discard") { [self] (with: Decision) in
            let topic = try checkedTopic(with.agent, decision: with)
            if with.comparison == nil {
                guard !topic.workFolder.isEmpty, engine.changes[topic.id]?.isEmpty == false else { throw door.refusal(.nothingChanged) }
            }
            return try door.carryOut { engine.discardCopy(with.agent) }
        }
        commands.onAsk("desk.undo") { [self] (with: Decision) in
            try undoable(with.agent, decision: with)
            var review: (topic: UUID, changes: [FileChange])?
            let answer = try door.carryOut { review = engine.requestUndo(with.agent) }
            return UndoAnswer(notice: answer.notice, topic: review?.topic, review: review?.changes)
        }
        commands.onAsk("desk.undoFiles") { [self] (with: Undo) in
            let topic = try undoable(with.agent)
            guard topic.id == with.topic, !with.paths.isEmpty else { throw door.refusal(.nothingToUndo) }
            return try door.carryOut { engine.undoRound(with.agent, topicID: with.topic, reviewedPaths: with.paths) }
        }
        commands.onAsk("desk.recover") { [self] (with: DeskDoor.Agent) in
            let topic = try door.openTopic(of: with.agent)
            try door.canSave()
            guard engine.recoveryNotices[topic.id]?.action == .recover else { throw door.refusal(.nothingToRecover) }
            return try door.carryOut { engine.recover(with.agent) }
        }
        commands.onAsk("desk.finishRecovery") { [self] (with: Finish) in
            let topic = try door.openTopic(of: with.agent)
            try door.canSave()
            guard let seen = notices[topic.id], seen.number == with.recovery else { throw door.refusal(.recoveryChanged) }
            guard seen.notice.canFinishManually else { throw door.refusal(.nothingToRecover) }
            return try door.carryOut { engine.finishManualRecovery(with.agent, topicID: topic.id, notice: seen.notice) }
        }
    }

    #if os(Windows)
    private func discard(_ input: Decision) throws -> DiscardReply {
        let previous = pendingDiscard
        pendingDiscard = nil
        let answer: DeskEngine.DiscardQuestion?
        if let number = input.confirmation {
            guard let previous, previous.number == number, previous.comparison == input.comparison,
                  let erase = input.erase else { throw door.refusal(.comparisonChanged) }
            if !erase { return DiscardReply(discarded: false, notice: nil, question: nil) }
            answer = previous.question
        } else {
            guard input.erase == nil else { throw door.refusal(.comparisonChanged) }
            answer = nil
        }
        let topic = try checkedTopic(input.agent, decision: input)
        guard topic.id == input.topic, !topic.workFolder.isEmpty else { throw door.refusal(.comparisonChanged) }
        let engine = host.desk.engine
        guard input.comparison != nil || engine.changes[topic.id]?.isEmpty == false else {
            throw door.refusal(.nothingChanged)
        }
        var question: DeskEngine.DiscardQuestion?
        let done = try door.carryOut { question = engine.discardReviewedCopy(input.agent, topic: topic.id, answer: answer) }
        guard let question else { return DiscardReply(discarded: true, notice: done.notice, question: nil) }
        let number = UUID()
        pendingDiscard = (number, input.comparison, question)
        let prompt = DiscardPrompt(number: number, message: question.refusal.message(english: door.words.language == .english))
        return DiscardReply(discarded: false, notice: nil, question: prompt)
    }
    #endif

    private func checkedTopic(_ agent: MemberID, decision: Decision? = nil) throws -> Conversation {
        let topic = try door.openTopic(of: agent)
        try door.canSave()
        if let asked = decision?.topic, topic.id != asked { throw door.refusal(.comparisonChanged) }
        host.desk.engine.refresh(topic.id)
        guard host.desk.engine.recoveryNotices[topic.id] == nil else { throw door.refusal(.needsRecovery) }
        if let number = decision?.comparison {
            guard decision?.topic == topic.id, let shown = displayed[agent], shown.number == number,
                  shown.state == failure(topic) else { throw door.refusal(.comparisonChanged) }
        } else if let problem = comparisonProblem(topic) {
            throw HostError("comparisonFailed", problem)
        }
        return topic
    }

    /// The open topic when its task copy holds changes.
    @discardableResult
    private func copy(of agent: MemberID) throws -> Conversation {
        let topic = try checkedTopic(agent)
        guard !topic.workFolder.isEmpty, host.desk.engine.changes[topic.id]?.isEmpty == false else { throw door.refusal(.nothingChanged) }
        return topic
    }

    @discardableResult
    private func undoable(_ agent: MemberID, decision: Decision? = nil) throws -> Conversation {
        let topic = try checkedTopic(agent, decision: decision)
        guard host.desk.engine.undoable.contains(topic.id) else { throw door.refusal(.nothingToUndo) }
        return topic
    }
}
