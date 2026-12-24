import Foundation

/// Which part of ZCode's history belongs to this turn. A new session holds
/// only this turn; a resumed one also holds everything recorded before the send.
/// Keeps the difference out of `ZCode.runTurn`, so a new kind of turn is a new case here.
enum ZCodeTurnScope {
    case fresh
    case resumed(ZCodeResumeBoundary)

    /// Call before session/send. A resume reads the history once to note the existing user messages.
    static func beforeSend(resumeID: String?, read: () throws -> [String: Any]) throws -> ZCodeTurnScope {
        guard resumeID != nil else { return .fresh }
        return .resumed(try ZCodeResumeBoundary(beforeSend: try read()))
    }

    /// The part of a snapshot that belongs to this turn, or nil while this turn has not appeared yet.
    func current(in snapshot: [String: Any]) throws -> [String: Any]? {
        switch self {
        case .fresh: return snapshot
        case .resumed(let boundary): return try boundary.current(in: snapshot)
        }
    }

    /// The reply to return once the turn is done.
    /// A new session reads once more and checks receipts again. For a resume, the streamed
    /// text is already the completed, receipt-checked answer, and a second read could
    /// return an older snapshot or another turn.
    func finalReply(streamed last: String, input: ZCodeTurnInput, read: () throws -> [String: Any]) throws -> String {
        switch self {
        case .fresh:
            let snapshot = try read()
            _ = try input.verifyReceipt(snapshot, completed: true)
            let final = ZCode.turnResult(snapshot).text
            return final.isEmpty ? last : final
        case .resumed:
            return last
        }
    }
}
