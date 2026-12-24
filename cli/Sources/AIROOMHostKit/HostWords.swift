import AIROOMCore
import Foundation

/// The one place where the host turns what the core reports into words for the
/// owner. The Mac app keeps its own wording files; once those are shared, only
/// this type changes.
struct HostWords {
    let language: InterfaceLanguage

    @MainActor init(_ host: WorkstationHost) { language = host.archive.settings.language }

    func pick(_ chinese: String, _ english: String) -> String { language == .english ? english : chinese }

    func attention(_ reason: AttentionReason) -> (title: String, detail: String) { reason.chinese }

    /// What the core reports when no call is waiting for it.
    func notice(_ report: WorkstationReport) -> HostNotice? {
        switch report {
        case .desk(let report): desk(report)
        case .member(let report): deskProposal(report)
        case .saveFailed(let error, _): HostNotice(text: pick("這次沒有存檔成功：", "This was not saved: ") + self.error(error), isProblem: true)
        default: nil
        }
    }

    func error(_ error: any Error) -> String { error.localizedDescription }
}
