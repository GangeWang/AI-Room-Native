import Combine
import AIROOMCore

@MainActor
final class WorkbenchStatus: ObservableObject {
    @Published var message: String?

    func text(_ key: String, language: InterfaceLanguage) -> String {
        LocalizedUI.text(key, language: language)
    }
}
