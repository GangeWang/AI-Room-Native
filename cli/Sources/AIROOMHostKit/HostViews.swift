import Foundation

/// What a page shows, in named parts. A part is a value, sent whole when it
/// changed, or a list, of which only the changed entries are sent.
package struct ViewContent {
    package struct Entry {
        package let id: String, value: any Encodable & Equatable
        package init(_ id: String, _ value: any Encodable & Equatable) { self.id = id; self.value = value }
    }
    package var values: [String: any Encodable & Equatable]
    package var lists: [String: [Entry]]

    package init(values: [String: any Encodable & Equatable] = [:], lists: [String: [Entry]] = [:]) {
        self.values = values
        self.lists = lists
    }

    static func list<Item: Identifiable & Encodable & Equatable>(_ items: [Item]) -> [Entry] where Item.ID == UUID {
        items.map { Entry($0.id.uuidString, $0) }
    }
}

/// The difference between what the client has and what it should have.
struct ViewLine: Encodable {
    struct List: Encodable {
        /// Every id in order, when the order or the set of entries changed.
        var order: [String]?
        var put: [String: WireValue] = [:]
    }
    let view: String, key: String
    /// The client forgets what it had: this line holds everything. `gone` instead: there is no such thing.
    var reset: Bool?, gone: Bool?
    var set: [String: WireValue] = [:]
    var lists: [String: List] = [:]

    var isEmpty: Bool { reset == nil && gone == nil && set.isEmpty && lists.isEmpty }

    init(view: String, key: String, from old: ViewContent?, to new: ViewContent?) {
        self.view = view
        self.key = key
        guard let new else { gone = true; return }
        // An omitted field or list has left the view (for example, the last project was deleted).
        // Reset that view once so the client cannot keep using its former details or actions.
        let old = old.flatMap { previous in
            previous.values.keys.allSatisfy { new.values[$0] != nil } && previous.lists.keys.allSatisfy { new.lists[$0] != nil }
                ? previous : nil
        }
        if old == nil { reset = true }
        for (name, value) in new.values where !Self.same(value, old?.values[name]) { set[name] = WireValue(value) }
        for (name, entries) in new.lists {
            let before = old?.lists[name]
            var known: [String: any Encodable & Equatable] = [:]
            for entry in before ?? [] { known[entry.id] = entry.value }
            var list = List()
            for entry in entries where !Self.same(entry.value, known[entry.id]) { list.put[entry.id] = WireValue(entry.value) }
            if before.map({ $0.map(\.id) }) != entries.map(\.id) { list.order = entries.map(\.id) }
            if list.order != nil || !list.put.isEmpty { lists[name] = list }
        }
    }

    private static func same(_ first: any Encodable & Equatable, _ second: (any Encodable & Equatable)?) -> Bool {
        func equal<T: Equatable>(_ a: T, _ b: any Equatable) -> Bool { (b as? T) == a }
        guard let second else { return false }
        return equal(first, second)
    }
}

/// Keeps the views the client has open up to date. Changes that come close
/// together are sent as one, and nothing new is worked out while the client has
/// not taken the last lines, however long that lasts.
@MainActor
final class HostViews {
    typealias Build = (String) -> ViewContent?
    private struct Open { let view: String, key: String, build: Build; var sent: ViewContent?; var isNew = true }

    private let output: HostOutput
    private let pause: Duration
    private var builders: [String: (build: Build, close: ((String) -> Void)?)] = [:]
    private var open: [String: Open] = [:]
    private var isStale = false, isWaiting = false, linesUnderway = 0

    init(output: HostOutput, pause: Duration = .milliseconds(30)) {
        self.output = output
        self.pause = pause
    }

    func add(_ view: String, onClose: ((String) -> Void)? = nil, _ build: @escaping Build) {
        builders[view] = (build, onClose)
    }

    func open(_ view: String, key: String) throws {
        guard let page = builders[view] else { throw HostError("unknownView", view) }
        close(view, key: key)
        open[view + "/" + key] = Open(view: view, key: key, build: page.build)
        changed()
    }

    func close(_ view: String, key: String) {
        if open.removeValue(forKey: view + "/" + key) != nil { builders[view]?.close?(key) }
    }

    /// May be called before the change itself: the views are read later.
    func changed() {
        isStale = true
        guard !isWaiting, linesUnderway == 0, !open.isEmpty else { return }
        isWaiting = true
        Task { [weak self] in
            await Task.yield()
            self?.send()
        }
    }

    private func send() {
        isStale = false
        for (id, entry) in open {
            let content = entry.build(entry.key)
            let line = ViewLine(view: entry.view, key: entry.key, from: entry.isNew ? nil : entry.sent, to: content)
            // A view that is gone is said to be so once.
            guard !line.isEmpty, entry.isNew || content != nil || entry.sent != nil else { continue }
            open[id]?.sent = content
            open[id]?.isNew = false
            linesUnderway += 1
            // A client stalled on stdout must not retain the whole page graph.
            output.send(line) { [weak self] in
                Task { @MainActor [weak self] in self?.lineTaken() }
            }
        }
        Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            self?.isWaiting = false
            self?.sendAgainIfStale()
        }
    }

    private func lineTaken() {
        linesUnderway -= 1
        sendAgainIfStale()
    }

    private func sendAgainIfStale() { if isStale { changed() } }
}
