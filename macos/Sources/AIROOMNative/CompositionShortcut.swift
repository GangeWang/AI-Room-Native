import AppKit
import Carbon.HIToolbox

/// Only the three send inputs participate. A field editor belongs to its
/// control only for the duration of an edit, unlike a multiline text view.
@MainActor
protocol CommandReturnInput: NSView {
    var shortcut: CompositionShortcut { get }
    var editingView: NSTextView? { get }
    func publishInput()
}

/// The IME may commit while Command is going down, before SwiftUI sees Return.
/// Reserve only that gesture. A later, deliberate key press can send normally.
@MainActor
final class CompositionShortcut: NSObject {
    private weak var input: (any CommandReturnInput)?
    private var monitor: Any?
    private var reserved = false

    // A field editor can have marked text without having notified its
    // NSTextField delegate of a committed value yet.
    var hasMarkedText: Bool { input?.editingView?.hasMarkedText() == true }

    func attach(to input: any CommandReturnInput) {
        detach()
        self.input = input
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            guard let self else { return event }
            return self.filter(event)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(resigned),
            name: NSWindow.didResignKeyNotification, object: nil)
    }

    func detach(from owner: (any CommandReturnInput)? = nil) {
        // SwiftUI can mount a replacement before dismantling its predecessor.
        if let owner, input !== owner { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
        input = nil
        reset()
    }

    func reset() { reserved = false }

    @objc private func resigned(_ note: Notification) {
        if note.object as? NSWindow === input?.window { reset() }
    }

    func filter(_ event: NSEvent) -> NSEvent? {
        guard let input, let window = input.window, (event.window ?? NSApp.keyWindow) === window,
              let editor = input.editingView, editor === window.firstResponder, editor.isEditable else {
            reset()
            return event
        }
        let command = event.modifierFlags.contains(.command)
        // keyCode is only defined for keyboard events.
        var isReturn: Bool {
            Int(event.keyCode) == kVK_Return || Int(event.keyCode) == kVK_ANSI_KeypadEnter
        }
        switch event.type {
        case .keyUp:
            // Some IMEs unmark before AppKit delivers Command's flagsChanged.
            // Only carry the last typing gesture across that gap. A separate
            // confirmation, click or change of input cancels it.
            if !command {
                reserved = !isReturn && Int(event.keyCode) != kVK_Escape && editor.hasMarkedText()
            }
        case .flagsChanged:
            if !command { reset() }
            else if Int(event.keyCode) == kVK_Command || Int(event.keyCode) == kVK_RightCommand {
                reserved = reserved || editor.hasMarkedText()
            }
        case .keyDown:
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard isReturn, modifiers == .command else {
                reset()
                return event
            }
            // Holding Return is not a second deliberate press.
            if event.isARepeat { return nil }
            guard reserved || editor.hasMarkedText() else {
                // SwiftUI's ⌘Return shortcut matches CR, while keypad Enter sends ETX.
                // Replace only this event so the existing button still owns enablement and delivery.
                guard Int(event.keyCode) == kVK_ANSI_KeypadEnter else { return event }
                return NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow,
                    modifierFlags: event.modifierFlags.subtracting(.numericPad), timestamp: event.timestamp,
                    windowNumber: event.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                    isARepeat: false, keyCode: UInt16(kVK_Return)) ?? event
            }
            reset()
            // The input method may still have a conversion after the editor
            // unmarks. End it once for either ordering, keeping any replacement
            // range intact for a synchronous final commit.
            editor.inputContext?.discardMarkedText()
            if editor.hasMarkedText() { editor.unmarkText() }
            input.publishInput()
            return nil
        case .leftMouseDown, .rightMouseDown:
            reset()
        default:
            break
        }
        return event
    }
}
