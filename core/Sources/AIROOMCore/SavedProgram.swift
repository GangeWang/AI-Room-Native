import Foundation

/// Persist the selection under the original JSON key. Only a recognized string
/// authorizes execution. Retain unrecognized values without displaying raw objects.
struct SavedProgram: Codable, Equatable, Sendable {
    private let raw: JSONValue

    init(_ executor: Executor) { raw = .string(executor.rawValue) }
    init(from decoder: Decoder) throws {
        // Even an out-of-range number must not invalidate the entire archive.
        raw = (try? JSONValue(from: decoder)) ?? .string(Executor.unavailable.rawValue)
    }
    func encode(to encoder: Encoder) throws { try raw.encode(to: encoder) }

    var name: String? { raw.string }
    var executor: Executor { name.flatMap(Executor.init(rawValue:)) ?? .unavailable }
}

/// The same explanation is used by a member card, a project and a direct CLI call.
/// A malformed saved value is never interpolated into an error message.
package struct UnavailableProgramError: LocalizedError, Equatable, Sendable {
    let name: String?
    let language: InterfaceLanguage

    package init(name: String? = nil, language: InterfaceLanguage) {
        self.name = name
        self.language = language
    }

    package var errorDescription: String? { message }

    package var message: String {
        guard let name, !name.isEmpty, name != Executor.unavailable.rawValue else {
            return language == .english
                ? "This member is paused because the saved program is not supported. Update AI Room or choose another program on the member card, then enable the member."
                : FailureNote.programUnknown.text()
        }
        let display = String(name.prefix(80))
        return language == .english
            ? "This version cannot run “\(display)”. The member is paused. Update AI Room or choose another program on the member card, then enable the member."
            : FailureNote.programUnsupported.text(display)
    }
}

package extension MemberCard {
    func unavailableNotice(in language: InterfaceLanguage) -> String {
        UnavailableProgramError(name: executorName, language: language).message
    }
}
