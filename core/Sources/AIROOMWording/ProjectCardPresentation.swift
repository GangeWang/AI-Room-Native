import AIROOMCore
import Foundation

/// The records a project posts in its meeting room, with the app's own headings in the interface
/// language. The plan, reports, opinions and reasons inside stay as they were written.
package struct ProjectCardPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }
    private var names: NamePresentation { NamePresentation(language: language) }

    package func text(_ saved: String) -> String {
        guard language == .english, saved.hasPrefix("【") else { return saved }
        let lines = saved.components(separatedBy: "\n")
        if let d = ProjectCard.plan.details(in: lines[0]) { return plan(version: d[0], saved) }
        if let d = ProjectCard.ruling.details(in: lines[0]) { return ruling(task: d[0], judge: d[1], Array(lines.dropFirst())) }
        if let card = started(saved) { return card }
        guard let match = ProjectCard.read(saved, among: [.acceptedKeepingFiles, .accepted, .rejected, .roundReport, .completed]) else { return saved }
        let d = match.details
        switch match.note {
        case .accepted: return "[Review · \(names.round(d[0]))] Accepted and written back to the project folder."
        case .acceptedKeepingFiles: return "[Review · \(names.round(d[0]))] Accepted.\n\(d[1])"
        case .rejected: return "[Review · \(names.round(d[0]))] Rejected: \(d[1])"
        case .roundReport: return "[\(names.round(d[0])) · Round report]\n\n\(d[1])"
        case .completed: return "[Work summary]\n\n\(d[0])"
        default: return saved
        }
    }

    /// The labelled parts stand at the end in a fixed order. Reading them from the end leaves
    /// a goal that happens to contain the same label untouched.
    private func plan(version: String, _ saved: String) -> String {
        var parts = saved.components(separatedBy: "\n\n"), tail: [String] = []
        parts[0] = "[Plan · version \(version)]"
        for card in [ProjectCard.size, .acceptance, .deliverables, .scope] {
            guard parts.count > 2, let last = parts.last, let d = card.details(in: last) else { continue }
            parts.removeLast()
            switch card {
            case .size: tail.insert("Rounds: \(d[0]) · Tasks: \(d[1])", at: 0)
            case .acceptance: tail.insert("Acceptance: \(d[0])", at: 0)
            case .deliverables: tail.insert("Deliverables: \(d[0])", at: 0)
            default: tail.insert("Scope: \(d[0])", at: 0)
            }
        }
        return (parts + tail).joined(separator: "\n\n")
    }

    private func started(_ saved: String) -> String? {
        let mark = ProjectCard.startNote.text("")
        let cut = saved.range(of: mark)
        guard let d = ProjectCard.started.details(in: cut.map { String(saved[..<$0.lowerBound]) } ?? saved) else { return nil }
        let level = ReviewLevel.allCases.first { $0.title == d[2] }.map { ProjectLabels(language: language).review($0).title } ?? d[2]
        return "[Start · \(names.round(d[0]))] Plan version \(d[1]) approved. Review level: \(level)."
            + (cut.map { "\nNote: \(saved[$0.upperBound...])" } ?? "")
    }

    private func ruling(task: String, judge: String, _ lines: [String]) -> String {
        let by = ProjectCard.judge.details(in: judge).map { " (ruled by \($0[0]), the lead)" } ?? judge
        let body = lines.map { line -> String in
            guard let match = ProjectCard.read(line, among: [.forAuthor, .forReview, .rulingReason]) else { return line }
            switch match.note {
            case .forAuthor: return "- For the author: \(match.details[0])"
            case .forReview: return "- Review upheld: \(match.details[0])"
            default: return "  Reason: \(match.details[0])"
            }
        }
        return (["[Ruling · \(names.task(task))]\(by)"] + body).joined(separator: "\n")
    }
}
