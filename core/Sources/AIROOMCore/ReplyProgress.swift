/// Tracks only model output for one request. A localized placeholder is never a frame.
/// The caller checks the run or delivery state before accepting progress, and writes
/// the final answer or failure unconditionally, even if it is shorter.
@MainActor
public final class ReplyProgress {
    private var length = 0

    public init() {}

    func accepts(_ text: String) -> Bool {
        let count = text.count
        guard count > 0, count >= length else { return false }
        length = count
        return true
    }
}
