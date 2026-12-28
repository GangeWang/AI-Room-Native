#if os(Windows)
import AIROOMFiles

package typealias RecycleFailure = AIROOMFiles.WindowsRecycleFailure

struct PartialRetirement: Error {
    let work: String
    let refusal: RecycleFailure
}

func retirementNotices(_ error: any Error, english: Bool) -> [String]? {
    if let partial = error as? PartialRetirement {
        return [partial.refusal.message(english: english), CommandLogText.restoreWorktree.text(partial.work, english: english)]
    }
    if let refusal = error as? RecycleFailure { return [refusal.message(english: english)] }
    return nil
}

extension RecycleFailure {
    /// Command rooms save this line. The desk and projects use the same wording
    /// for immediate feedback, preserving the path as a single verbatim field.
    package func message(english: Bool) -> String {
        let line: CommandLogText = switch reason {
        case .pathTooLong: .recycleLongPath
        case .inUse: .recycleBusy
        case .accessDenied: .recycleDenied
        case .unsafeName: .recycleName
        case .unavailable: .recycleUnavailable
        case .unconfirmed: .recycleUnconfirmed
        }
        return line.text(path, english: english)
    }
}
#endif

extension CommandRoom {
    package var isRetryingRecycle: Bool {
        #if os(Windows)
        guard let delivery, delivery.recyclePending == true, delivery.pushed, !delivery.retired,
              status == .finished, project == nil, delivery.head == head, delivery.branch == branch else { return false }
        return true
        #else
        return false
        #endif
    }
}
