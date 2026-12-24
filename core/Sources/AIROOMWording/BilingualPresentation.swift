import AIROOMCore

/// Choose only the requested text. Formatting the unused branch can evaluate an error twice.
package protocol BilingualPresentation {
    var language: InterfaceLanguage { get }
}

extension BilingualPresentation {
    package func pick(_ zh: @autoclosure () -> String, _ en: @autoclosure () -> String) -> String {
        language == .english ? en() : zh()
    }
}
