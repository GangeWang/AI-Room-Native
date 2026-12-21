import SwiftUI

/// Disabling a text editor ends its marked text. Record the input event
/// synchronously, before a save failure from the same edit can present UI.
@MainActor
final class WorkbenchComposition {
    var changed: (() -> Void)?
    private(set) weak var editor: NSView?
    private var active: ObjectIdentifier?
    private var finishing = false
    var isActive: Bool { active != nil || finishing }

    func update(_ owner: NSView, marked: Bool) {
        let id = ObjectIdentifier(owner)
        if marked {
            guard active != id else { return }
            active = id
            editor = owner
            // A new conversion can begin before the preceding event unwinds.
            finishing = false
            DispatchQueue.main.async { [weak self] in self?.changed?() }
        } else {
            guard active == id else { return }
            active = nil
            // An unmark callback can precede the last text edit in the same event.
            // Keep both the menu and the editor stable until AppKit finishes it.
            finishing = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.finishing else { return }
                self.finishing = false
                self.editor = nil
                self.changed?()
            }
        }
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
