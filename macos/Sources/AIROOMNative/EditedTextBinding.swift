import SwiftUI

extension Binding where Value == String {
    // TextField can echo its value on focus. Tab also focuses the next field.
    // Compare the current bytes so even a change in a path's Unicode representation is kept.
    @MainActor
    static func editedText(get: @escaping () -> String, set: @escaping (String) -> Void) -> Binding<String> {
        Binding(get: get, set: { value in
            guard !value.utf8.elementsEqual(get().utf8) else { return }
            set(value)
        })
    }

    @MainActor
    var ignoringTextEcho: Binding<String> {
        .editedText(get: { wrappedValue }, set: { wrappedValue = $0 })
    }
}

extension Binding where Value == Int {
    @MainActor
    static func editedPort(get: @escaping () -> Int, set: @escaping (Int) -> Void) -> Binding<Int> {
        Binding(get: get, set: { value in
            guard value != get() else { return }
            set(value)
        })
    }
}
