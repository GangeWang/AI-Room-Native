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
    @Published var message: String?

    func prompt(unverifiedCopy: URL?) -> WorkbenchPrompt? {
        // A pending restore owns the decision, even if its report also set a message.
        if let unverifiedCopy { return .restore(unverifiedCopy) }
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
