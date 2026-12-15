/// Hold a subscription while observing. Dropping it or cancelling releases the callback.
@MainActor
package final class WillChangeSubscription {
    fileprivate var body: (() -> Void)?

    fileprivate init(_ body: @escaping () -> Void) {
        self.body = body
    }

    package func cancel() { body = nil }
}

/// Announce the previous value synchronously, without requiring a desktop UI framework.
@MainActor
final class WillChangeObservers {
    private struct Entry {
        weak var token: WillChangeSubscription?
    }
    private var entries: [Entry] = []

    func observe(_ body: @escaping () -> Void) -> WillChangeSubscription {
        entries.removeAll { $0.token?.body == nil }
        let token = WillChangeSubscription(body)
        entries.append(Entry(token: token))
        return token
    }

    func send(legacy: (() -> Void)?) {
        // Registration during delivery starts next time. Cancellation takes effect immediately.
        let snapshot = entries
        legacy?()
        for entry in snapshot { entry.token?.body?() }
    }
}
