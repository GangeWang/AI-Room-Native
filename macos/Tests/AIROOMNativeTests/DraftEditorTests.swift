import AppKit
import SwiftUI
import XCTest
@testable import AIROOMNative

@MainActor
final class DraftEditorTests: XCTestCase {
    // A caller outside the desk only needs to express equality, not a topic or a hash.
    private struct Field: Equatable {
        let record: Int
        let name: String
    }

    private let title = Field(record: 1, name: "title")

    private func textView(in view: NSView) -> NSTextView? {
        if let view = view as? NSTextView, !view.isFieldEditor { return view }
        for child in view.subviews {
            if let editor = textView(in: child) { return editor }
        }
        return nil
    }

    private func mount<Content: View>(_ host: NSHostingView<Content>) throws -> (NSWindow, NSTextView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 140),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(textView(in: host))
        if editor.isEditable { XCTAssertTrue(window.makeFirstResponder(editor)) }
        return (window, editor)
    }

    func testSameTextInAnotherFieldEndsCompositionAndStartsFreshHistory() throws {
        var first: [String] = []
        var second: [String] = []
        var composing: Bool?
        let host = NSHostingView(rootView: DraftEditor(target: title, text: "") { text, marked in
            first.append(text)
            composing = marked
        })
        let (window, editor) = try mount(host)
        defer { window.close() }
        let undo = try XCTUnwrap(editor.undoManager)
        editor.insertText("draft", replacementRange: editor.selectedRange())
        XCTAssertTrue(undo.canUndo)
        editor.setMarkedText("字", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: editor.selectedRange())
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(first.last, "draft字")
        XCTAssertEqual(composing, true)
        let before = first

        let notes = Field(record: 1, name: "notes")
        host.rootView = DraftEditor(target: notes, text: "draft字") { text, marked in
            second.append(text)
            composing = marked
        }
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(textView(in: host) === editor)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertFalse(undo.canUndo)
        XCTAssertFalse(undo.canRedo)
        XCTAssertEqual(editor.string, "draft字")
        XCTAssertEqual(first, before)
        XCTAssertTrue(second.isEmpty)

        editor.insertText("!", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
        XCTAssertEqual(first, before)
        XCTAssertEqual(second.last, "draft字!")
        XCTAssertEqual(composing, false)
    }

    func testRefreshPreservesSelectionAndRoutesMenuActionsToTheLatestHandler() throws {
        var first: [String] = []
        var latest: [String] = []
        let host = NSHostingView(rootView: DraftEditor(target: title, text: "") { text, _ in first.append(text) })
        let (window, editor) = try mount(host)
        defer { window.close() }
        editor.insertText("same", replacementRange: editor.selectedRange())
        let selection = NSRange(location: 1, length: 2)
        editor.setSelectedRange(selection)
        let before = first
        host.rootView = DraftEditor(target: title, text: "same") { text, _ in latest.append(text) }
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertTrue(latest.isEmpty)

        for (name, key, expected) in [("undo:", "z", ""), ("redo:", "Z", "same")] {
            let action = NSSelectorFromString(name)
            let item = NSMenuItem(title: name, action: action, keyEquivalent: key)
            XCTAssertTrue(editor.validateMenuItem(item))
            XCTAssertTrue(editor.tryToPerform(action, with: item))
            XCTAssertEqual(editor.string, expected)
            XCTAssertEqual(latest.last, expected)
            XCTAssertEqual(first, before)
        }
    }

    func testEditingFollowsTheCallersEnabledStateWithoutReplacingTheView() throws {
        var edits: [String] = []
        let draft = DraftEditor(target: title, text: "draft") { text, _ in edits.append(text) }
        let host = NSHostingView(rootView: draft.disabled(true))
        let (window, editor) = try mount(host)
        defer { window.close() }
        XCTAssertFalse(editor.isEditable)
        XCTAssertEqual(editor.string, "draft")
        XCTAssertTrue(edits.isEmpty)

        host.rootView = draft.disabled(false)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(textView(in: host) === editor)
        XCTAssertTrue(editor.isEditable)
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertTrue(edits.isEmpty)
        editor.insertText("!", replacementRange: NSRange(location: 5, length: 0))
        XCTAssertEqual(edits.last, "draft!")
        XCTAssertTrue(try XCTUnwrap(editor.undoManager).canUndo)

        host.rootView = DraftEditor(target: title, text: "draft!") { text, _ in
            edits.append(text)
        }.disabled(true)
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(editor.isEditable)
        XCTAssertEqual(editor.string, "draft!")
        let item = NSMenuItem(title: "Undo", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        XCTAssertFalse(editor.validateMenuItem(item))
    }

    func testExternalReplacementPreservesTheCallersExactUnicodeEncoding() throws {
        var edits: [String] = []
        let host = NSHostingView(rootView: DraftEditor(target: title, text: "") { text, _ in edits.append(text) })
        let (window, editor) = try mount(host)
        defer { window.close() }
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        XCTAssertEqual(composed, decomposed)
        editor.insertText(composed, replacementRange: editor.selectedRange())
        XCTAssertTrue(editor.string.utf8.elementsEqual(composed.utf8))
        let undo = try XCTUnwrap(editor.undoManager)
        XCTAssertTrue(undo.canUndo)
        let before = edits

        host.rootView = DraftEditor(target: title, text: decomposed) { text, _ in edits.append(text) }
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(editor.string.utf8.elementsEqual(decomposed.utf8))
        XCTAssertFalse(undo.canUndo)
        XCTAssertEqual(edits, before)
    }
}
