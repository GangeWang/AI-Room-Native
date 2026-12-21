import AppKit
import Combine
import Foundation
import AIROOMCore
import AIROOMPresentation

enum WorkbenchPrompt: Equatable {
    case restore(URL)
    case notice(String)
}

@MainActor
final class WorkbenchStatus: ObservableObject {
    // When an IME ends an edit before the overlay mounts, the window may
    // already have lost its original responder. Keep only a weak reference.
    private(set) weak var deferredEditor: NSView?
    @Published var message: String? {
        didSet {
            if message == nil {
                deferredEditor = nil
            } else if let editor = composition.editor {
                deferredEditor = editor
            }
        }
    }
    let composition = WorkbenchComposition()

    init() {
        composition.changed = { [weak self] in self?.objectWillChange.send() }
    }

    func prompt(unverifiedCopy: URL?) -> WorkbenchPrompt? {
        // A pending restore owns the decision, even if its report also set a message.
        if let unverifiedCopy { return .restore(unverifiedCopy) }
        guard !composition.isActive else { return nil }
        return message.map(WorkbenchPrompt.notice)
    }

    func dismissNotice(_ displayed: String) {
        // A later report may have arrived between drawing the button and its action.
        if message == displayed { message = nil }
    }

    func text(_ key: String, language: InterfaceLanguage) -> String {
        LocalizedUI.text(key, language: language)
    }
}
