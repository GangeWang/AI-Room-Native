/// The role shown before a person's name in a live show. The log keeps the Chinese label, which
/// members read; the page and the OBS chat panel use the interface language.
package enum LiveSpeakerLabel {
    package static let viewer = "觀眾"

    /// Nil when `saved` is not one of the two roles.
    package static func english(_ saved: String) -> String? {
        if saved == LiveShowPolicy.hostLabel { return "Host" }
        if saved == viewer || saved == "\(viewer) · \(viewer)" { return "Viewer" }
        for (role, label) in [(LiveShowPolicy.hostLabel, "Host"), (viewer, "Viewer")] {
            let prefix = role + " · "
            guard saved.hasPrefix(prefix) else { continue }
            let name = String(saved.dropFirst(prefix.count))
            return "\(label) · \(name == AppName.anonymousViewer.rawValue ? "Anonymous" : name)"
        }
        return nil
    }

    static func onScreen(_ saved: String, in language: InterfaceLanguage) -> String {
        language == .english ? english(saved) ?? saved : saved
    }
}
