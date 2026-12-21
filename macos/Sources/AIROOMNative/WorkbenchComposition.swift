import SwiftUI

/// Disabling a text editor ends its marked text. Record the input event
/// synchronously, before a save failure from the same edit can present UI.
@MainActor
final class WorkbenchComposition {
    var changed: (() -> Void)?
    private var active: ObjectIdentifier?
    var isActive: Bool { active != nil }

    func update(_ owner: NSView, marked: Bool) {
        let id = ObjectIdentifier(owner)
        if marked {
            guard active != id else { return }
            active = id
        } else {
            guard active == id else { return }
            active = nil
        }
        // Field editors may resign while SwiftUI is dismantling a page.
        DispatchQueue.main.async { [weak self] in self?.changed?() }
    }
}

private enum WorkbenchCompositionKey: EnvironmentKey {
    static let defaultValue: WorkbenchComposition? = nil
}

extension EnvironmentValues {
    var workbenchComposition: WorkbenchComposition? {
        get { self[WorkbenchCompositionKey.self] }
        set { self[WorkbenchCompositionKey.self] = newValue }
    }
}
