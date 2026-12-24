import AIROOMCore
import Foundation

/// The one place where the host turns what the core reports into words for the
/// owner. The Mac app keeps its own wording files; once those are shared, only
/// this type changes.
struct HostWords {
    let language: InterfaceLanguage

    @MainActor init(_ host: WorkstationHost) { language = host.archive.settings.language }

    func attention(_ reason: AttentionReason) -> (title: String, detail: String) { reason.chinese }

    func error(_ error: any Error) -> String { error.localizedDescription }
}
