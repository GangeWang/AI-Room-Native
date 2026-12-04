import Foundation

/// The message of a per-file commit in a command room: the member's own words,
/// then trailers that tie the commit to its room, task and member.
public enum CommandCommitMessage {
    public static let maxSubject = 72
    public static let trailerPrefix = "AIROOM-"

    public static func make(summary: String, path: String, room: UUID, task: UUID, member: String) -> String {
        // A member cannot write the trailers itself: they say who did the work.
        let lines = summary.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.lowercased().hasPrefix(trailerPrefix.lowercased()) }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var subject = text.split(separator: "\n").first.map(String.init) ?? ""
        var body = text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if subject.isEmpty { subject = "Update \(path)" }
        if subject.count > maxSubject {
            // Keep every word: the cut part leads the body.
            body = (String(subject.dropFirst(maxSubject - 1)) + (body.isEmpty ? "" : "\n\n" + body))
            subject = String(subject.prefix(maxSubject - 1)) + "…"
        }
        var message = subject
        if !body.isEmpty { message += "\n\n" + body }
        message += "\n\n\(trailerPrefix)Room: \(room.uuidString)"
        message += "\n\(trailerPrefix)Task: \(task.uuidString)"
        message += "\n\(trailerPrefix)Member: \(oneLine(member))"
        return message
    }

    private static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
