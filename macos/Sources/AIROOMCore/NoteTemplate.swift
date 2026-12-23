import Foundation

/// A sentence with `%@` where a name or an error goes.
package struct SentenceTemplate: Sendable {
    private let words: String

    package init(_ words: String) { self.words = words }

    package var detailCount: Int { words.components(separatedBy: "%@").count - 1 }

    /// Details are inserted as they are, never read as a format.
    package func text(_ details: [String]) -> String {
        let parts = words.components(separatedBy: "%@")
        assert(details.count == detailCount, "“\(words)” takes \(detailCount) details")
        return zip(parts, details + [""]).map { $0 + $1 }.joined()
    }

    /// The details when `text` is this whole sentence, or nil for any other text.
    package func details(in text: String) -> [String]? {
        let parts = words.components(separatedBy: "%@")
        guard let first = parts.first, let last = parts.last, parts.count > 1 else { return text == words ? [] : nil }
        guard text.hasPrefix(first) else { return nil }
        var rest = text.dropFirst(first.count), found: [String] = []
        for part in parts.dropFirst().dropLast() {
            guard let range = rest.range(of: part) else { return nil }
            found.append(String(rest[..<range.lowerBound]))
            rest = rest[range.upperBound...]
        }
        guard rest.hasSuffix(last) else { return nil }
        return found + [String(rest.dropLast(last.count))]
    }
}

/// A sentence the app saves into a record. The writer and the reader share one template, so a
/// host can recognize the sentence and show it in another language while the saved text, and
/// what models read, stays the same.
package protocol NoteTemplate: RawRepresentable, CaseIterable, Sendable where RawValue == String {}

package extension NoteTemplate {
    /// The sentence to save.
    func text(_ details: String...) -> String { text(details) }

    func text(_ details: [String]) -> String { SentenceTemplate(rawValue).text(details) }

    /// The details when `text` is this whole sentence, or nil for any other text.
    func details(in text: String) -> [String]? { SentenceTemplate(rawValue).details(in: text) }

    /// The first of `notes` that `text` was written from.
    static func read<S: Sequence>(_ text: String, among notes: S) -> (note: Self, details: [String])? where S.Element == Self {
        for note in notes { if let details = note.details(in: text) { return (note, details) } }
        return nil
    }
}
