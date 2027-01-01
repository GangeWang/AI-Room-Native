import AIROOMCore
import Foundation

/// SwiftUI cancels this task when its view disappears or the attachment changes.
/// Never keep an open file, a worker thread or a lock during the delay.
@MainActor
enum AttachmentPreviewReader {
    static func read(_ load: () -> LocalStateStore.AttachmentPreview) async -> Data? {
        var delay = 50
        while !Task.isCancelled {
            let result = load()
            guard result == .busy else { return result.data }
            do { try await Task.sleep(for: .milliseconds(delay)) }
            catch { return nil }
            delay = min(delay * 2, 500)
        }
        return nil
    }
}
