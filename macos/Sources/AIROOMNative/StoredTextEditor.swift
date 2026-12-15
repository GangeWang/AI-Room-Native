import SwiftUI

/// Task and persona bindings persist each change. Keep the input method's provisional
/// text local until it commits, including across unrelated redraws of the same record.
struct StoredTextEditor: View {
    let record: UUID
    let generation: () -> Int
    @Binding var text: String
    @Environment(\.isEnabled) private var enabled
    @State private var composition: Composition?

    private struct Target: Equatable {
        let record: UUID
        let generation: Int
    }

    private struct Composition {
        let target: Target
        let original: String
        let visible: String
    }

    var body: some View {
        let target = Target(record: record, generation: generation())
        let visible = composition.flatMap { pending in
            enabled && pending.target == target && pending.original.utf8.elementsEqual(text.utf8)
                ? pending.visible : nil
        }
        DraftEditor(target: target, text: visible ?? text) { value, marked in
            // A restore can finish before SwiftUI replaces the old view's callback.
            guard enabled, generation() == target.generation else { return }
            if marked {
                composition = Composition(target: target, original: text, visible: value)
            } else {
                composition = nil
                if !text.utf8.elementsEqual(value.utf8) { text = value }
            }
        }
        // An earlier commit may reach SwiftUI in the same render as the next marked edit.
        // Discard only a composition that no longer belongs to the displayed source.
        .onChange(of: composition != nil && visible == nil) { _, stale in
            if stale { composition = nil }
        }
    }
}
