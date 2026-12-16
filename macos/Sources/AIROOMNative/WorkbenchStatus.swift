import Combine
import AIROOMCore
import AIROOMPresentation

@MainActor
final class WorkbenchStatus: ObservableObject {
    @Published var message: String?

    func text(_ key: String, language: InterfaceLanguage) -> String {
        LocalizedUI.text(key, language: language)
    }
}
