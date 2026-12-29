#if os(Windows)
import AIROOMFiles
import Foundation

/// Only private workspace artifacts belong here. No incoming URL, report or
/// ticket can select an arbitrary restore destination or permanent deletion.
package struct WorkspaceRecycleBin {
    package typealias Failure = WindowsRecycleFiles.Failure

    package struct Item: Equatable, Sendable {
        package let id: UUID
        package let original: URL
        package let location: URL
        package let date: Date
        package let canRestore: Bool
        package let sizeBytes: Int64?
        package let deskContext: WindowsDeskRecycleContext?
        // A whole, manually recoverable copy still needs the first rename
        // before a confirmed removal. A partial deletion already has it.
        var isWhole: Bool { location.lastPathComponent == "item" }
        package var manualReason: WindowsDeskRecycleContext.ManualReason? {
            isWhole ? deskContext?.manualReason : nil
        }
    }

    private struct Receipt: Codable {
        let nonce: UUID
        let date: Date
        let relative: [String]
        let owners: [UUID]
        let parent: WindowsRecycleFiles.Stamp
        let source: WindowsRecycleFiles.Stamp
        let deskContext: WindowsDeskRecycleContext?

        /// Bind the button and slot name to the exact receipt bytes. A second
        /// trip to the bin gets a new nonce even for the same file and name.
        static func id(for data: Data) -> UUID {
            let b = Array(ContentHash.sha256(data))
            return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                               b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
        }
    }

    private let root: URL
    package struct Listing {
        package var items: [Item] = []
        package var unavailable: [URL] = []
    }

    private let files: any WorkspaceRecycleIO
    private var trustedRoot: URL {
        if case .worktree = scope { return root.deletingLastPathComponent() }
        return root
    }
    private enum Scope: Sendable {
        case application
        case worktree(URL)
        case git(URL)
    }
    private let scope: Scope
    private var bin: URL {
        switch scope {
        case .application: root.appendingPathComponent("r", isDirectory: true)
        case .worktree, .git: root.appendingPathComponent(".recycle", isDirectory: true)
        }
    }
    private let ticket = "receipt.json"

    func slotLocation(_ id: UUID) -> URL { bin.appendingPathComponent(id.uuidString, isDirectory: true) }

    package init(root: URL) {
        self.init(root: root, files: NativeWorkspaceRecycleIO())
    }

    init(root: URL, files: any WorkspaceRecycleIO) {
        self.files = files
        self.root = root
        scope = .application
    }

    /// Only the checked room's immediate worktree is authorized. The trusted
    /// host retains this exact path for subsequent inspection and recovery.
    package init(commandArea: URL, worktree: URL) {
        self.init(commandArea: commandArea, worktree: worktree, files: NativeWorkspaceRecycleIO())
    }

    init(commandArea: URL, worktree: URL, files: any WorkspaceRecycleIO) {
        self.files = files
        root = commandArea
        scope = .worktree(worktree)
    }

    package init(commandData: URL, gitDirectory: URL) {
        self.init(commandData: commandData, gitDirectory: gitDirectory, files: NativeWorkspaceRecycleIO())
    }

    init(commandData: URL, gitDirectory: URL, files: any WorkspaceRecycleIO) {
        self.files = files
        root = commandData
        scope = .git(gitDirectory)
    }

    private func authorizedName() throws -> String? {
        let authorized: URL
        switch scope {
        case .application: return nil
        case .worktree(let url):
            guard root.lastPathComponent == RoomWorkspace.areaName else { throw Failure.unsafe }
            authorized = url
        case .git(let url):
            let name = url.lastPathComponent
            guard name.hasSuffix(".git"), UUID(uuidString: String(name.dropLast(4))) != nil else { throw Failure.unsafe }
            authorized = url
        }
        let name = authorized.lastPathComponent
        guard authorized.isFileURL, PathRules.windows.isPlainName(name),
              ![".git", ".recycle", RoomWorkspace.areaName].contains(name.lowercased()),
              root.appendingPathComponent(name, isDirectory: true).path.utf16.elementsEqual(authorized.path.utf16)
        else { throw Failure.unsafe }
        return name
    }

    private func relative(_ item: URL) throws -> [String] {
        let rules = PathRules.windows
        guard item.isFileURL, !item.absoluteURL.path(percentEncoded: true).contains("%00"),
              let path = rules.relative(item.path.replacingOccurrences(of: "\\", with: "/"),
                                        to: root.path.replacingOccurrences(of: "\\", with: "/")),
              let names = try? WorkspaceRoot.pathComponents(path) else { throw Failure.unsafe }
        if let allowed = try authorizedName() {
            guard names.count == 1, names[0].utf16.elementsEqual(allowed.utf16) else { throw Failure.unsafe }
        } else {
            guard (2...32).contains(names.count), names.first?.lowercased() != "r",
                  WorkspaceRecyclePolicy.allows(item, under: root) else { throw Failure.unsafe }
        }
        return names
    }

    private func expectsDirectory(_ parts: [String]) -> Bool {
        guard case .application = scope else { return true }
        return parts.last != "undo.json" && parts.last != "write-back.json"
    }

    private func original(_ receipt: Receipt) throws -> URL {
        let parts = receipt.relative
        guard (1...32).contains(parts.count), parts.allSatisfy(PathRules.windows.isPlainName),
              receipt.parent.directory, receipt.source.directory == expectsDirectory(parts) else { throw Failure.unsafe }
        var item = root
        for (index, component) in parts.enumerated() {
            item.appendPathComponent(component, isDirectory: index < parts.count - 1 || receipt.source.directory)
        }
        guard try relative(item).elementsEqual(parts, by: { $0.utf16.elementsEqual($1.utf16) }) else { throw Failure.unsafe }
        return item
    }

    /// A short project name and the short round inside it each have an
    /// independent reservation. Verify both, including the owner of keep-*.
    private func withOwners<T>(_ parts: [String], _ action: ([UUID]) throws -> T) throws -> T {
        guard case .application = scope else { return try action([]) }
        func visit(_ parent: URL, _ rest: ArraySlice<String>, _ owners: [UUID]) throws -> T {
            guard let part = rest.first else { return try action(owners) }
            let folder = parent.appendingPathComponent(part, isDirectory: true)
            let key: String
            if part.hasPrefix("keep-") {
                let fields = part.split(separator: "-")
                guard fields.count == 3, WorkspacePaths.short(String(fields[1])) else { throw Failure.unsafe }
                key = String(fields[1])
            } else if WorkspacePaths.short(part) {
                key = part
            } else {
                return try visit(folder, rest.dropFirst(), owners)
            }
            let marker = parent.appendingPathComponent(".id-" + key, isDirectory: false)
            return try files.withOwner(marker) { data in
                let mapped = parent.appendingPathComponent(key, isDirectory: true)
                guard let owner = try WorkspacePaths.identifier(of: mapped),
                      data.elementsEqual(owner.uuidString.utf8) else { throw Failure.unsafe }
                return try visit(folder, rest.dropFirst(), owners + [owner])
            }
        }
        return try visit(root, parts[...], [])
    }

    private func checked<T>(_ item: URL, matching expected: TransactionFiles.Entry?,
                            deskContext: WindowsDeskRecycleContext? = nil,
                            _ action: (TransactionFiles.Entry, Receipt) throws -> T) throws -> T {
        do {
            let parts = try relative(item)
            return try files.withDirectory(item.deletingLastPathComponent(), under: trustedRoot) { parent in
                try withOwners(parts) { owners in
                    guard let original = try files.entry(at: item) else { throw Failure.missing }
                    guard expected == nil || expected == original else { throw Failure.unsafe }
                    let identity = try files.identity(of: item)
                    guard identity.matches(original), identity.directory == expectsDirectory(parts) else { throw Failure.unsafe }
                    try files.checkReaders(item)
                    guard try files.entry(at: item) == original else { throw Failure.unsafe }
                    let receipt = Receipt(nonce: UUID(), date: Date(), relative: parts, owners: owners,
                                          parent: parent, source: identity, deskContext: deskContext)
                    return try action(original, receipt)
                }
            }
        } catch { throw WindowsRecycleFiles.failure(error) }
    }

    /// Stage a real metadata write without moving anything. This tests the
    /// private area's access rules before we commit the first of two moves.
    package func checkMove(_ item: URL) throws -> TransactionFiles.Entry {
        try checked(item, matching: nil) { entry, receipt in
            let data = try JSONEncoder().encode(receipt)
            let file = try files.writeReceipt(data, named: ticket, in: bin, under: trustedRoot, request: Receipt.id(for: data))
            let slot = file.deletingLastPathComponent()
            let directory = try files.withDirectory(slot, under: trustedRoot) { directory in
                try files.withReceipt(file) { saved in
                    guard data == saved else { throw Failure.unsafe }
                    return (directory, true)
                }
            }
            try files.withDirectory(bin, under: trustedRoot) { _ in
                try files.removeEmptyDirectory(slot, matching: directory)
            }
            return entry
        }
    }

    /// The actual rename is the commit point. A crash can leave an empty slot
    /// or the flushed ticket alone. Neither has a payload to offer the owner.
    @discardableResult
    package func move(_ item: URL) throws -> URL {
        try checked(item, matching: nil) { _, receipt in try store(item, receipt: receipt) }
    }

    @discardableResult
    package func move(_ item: URL, matching identity: TransactionFiles.Entry,
                      deskContext: WindowsDeskRecycleContext? = nil,
                      registering: (UUID) throws -> Void = { _ in }) throws -> URL {
        try checked(item, matching: identity, deskContext: deskContext) { _, receipt in
            try store(item, receipt: receipt, registering: registering)
        }
    }

    private func store(_ item: URL, receipt: Receipt, registering: (UUID) throws -> Void = { _ in }) throws -> URL {
        let data = try JSONEncoder().encode(receipt)
        let id = Receipt.id(for: data)
        let file = try files.writeReceipt(data, named: ticket, in: bin, under: trustedRoot, request: id)
        let slot = file.deletingLastPathComponent()
        let destination = slot.appendingPathComponent("item", isDirectory: receipt.source.directory)
        return try files.withDirectory(bin, under: trustedRoot) { _ in
            let (directory, failure) = try files.withDirectory(slot, under: trustedRoot) { directory in
                let failure: Failure? = try files.withReceipt(file) { saved in
                    guard saved == data, try files.children(of: slot).map(\.lastPathComponent) == [ticket] else {
                        throw Failure.unsafe
                    }
                    // Index external workspaces before the move. If the index
                    // could not be saved, retire just our own unused receipt.
                    do { try registering(id) }
                    catch { return (WindowsRecycleFiles.failure(error), true) }
                    try files.move(item, to: destination, matching: receipt.source)
                    return (nil, false)
                }
                return (directory, failure)
            }
            if let failure {
                try? files.removeEmptyDirectory(slot, matching: directory)
                throw failure
            }
            return destination
        }
    }

    func cancelRegistration(_ id: UUID, original: URL, matching expected: TransactionFiles.Entry) throws {
        let slot = slotLocation(id)
        try files.withDirectory(bin, under: trustedRoot) { _ in
            let stamp = try files.withDirectory(slot, under: trustedRoot) { directory in
                try files.withReceipt(slot.appendingPathComponent(ticket)) { data in
                    let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                    guard Receipt.id(for: data) == id, receipt.source.matches(expected),
                          try self.original(receipt).path.utf16.elementsEqual(original.path.utf16),
                          try files.identity(of: original) == receipt.source,
                          try files.children(of: slot).map(\.lastPathComponent) == [ticket] else { throw Failure.unsafe }
                    return (directory, true)
                }
            }
            try files.removeEmptyDirectory(slot, matching: stamp)
        }
    }

    package func contents(includeSizes: Bool = true) throws -> [Item] {
        try listing(includeSizes: includeSizes).items
    }

    /// The external location is not the authority for the catalog. Only open
    /// receipts previously registered in the trusted application state.
    package func contents(ids: Set<UUID>, includeSizes: Bool = true) throws -> [Item] {
        try listing(ids: ids, includeSizes: includeSizes).items
    }

    /// Errors opening the bin itself remain fatal. Errors confined to one
    /// slot must not hide healthy siblings or grant access to the bad slot.
    /// A targeted read is authorization-sensitive and still fails closed.
    func listing(ids: Set<UUID>? = nil, includeSizes: Bool = true) throws -> Listing {
        do {
            _ = try authorizedName()
            return try files.withDirectory(root, under: trustedRoot) { _ in
                guard try files.entry(at: bin) != nil else { return Listing() }
                return try files.withDirectory(bin, under: trustedRoot) { _ in
                    var result = Listing()
                    let candidates: Set<UUID>
                    if let ids {
                        candidates = ids
                    } else {
                        candidates = Set(try files.children(of: bin).compactMap { slot in
                            let name = slot.lastPathComponent
                            guard let id = UUID(uuidString: name) else { return nil }
                            guard id.uuidString == name else {
                                // A backup may have changed only the case. Its existence
                                // still prevents treating a project's copies as erased.
                                result.unavailable.append(slot)
                                return nil
                            }
                            return id
                        })
                    }
                    for id in candidates {
                        let slot = slotLocation(id)
                        do {
                            guard try files.entry(at: slot) != nil else { continue }
                            if let item = try access(id, consume: false, includeSizes: includeSizes, { item, _ in item }) {
                                result.items.append(item)
                            }
                        } catch {
                            guard ids == nil else { throw error }
                            result.unavailable.append(slot)
                        }
                    }
                    result.items.sort { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date }
                    result.unavailable.sort { $0.path < $1.path }
                    return result
                }
            }
        } catch { throw WindowsRecycleFiles.failure(error) }
    }

    /// Keep the receipt, its parent and every path component pinned while
    /// checking and using the stored entry. Never trust a client-supplied path.
    private func access<T>(_ id: UUID, consume: Bool, includeSizes: Bool = false, _ perform: (Item, Receipt) throws -> T) throws -> T? {
        let allowed = try authorizedName()
        let slot = slotLocation(id)
        return try files.withDirectory(bin, under: trustedRoot) { _ in
            let (directory, result): (WindowsRecycleFiles.Stamp, T?) = try files.withDirectory(slot, under: trustedRoot) { directory in
                let names = Set(try files.children(of: slot).map(\.lastPathComponent))
                if names.isEmpty || names == [ticket] { return (directory, nil) }
                let complete = names == [ticket, "item"]
                guard complete || names == [ticket, "removing"] else { throw Failure.unsafe }
                let file = slot.appendingPathComponent(ticket, isDirectory: false)
                let value: T? = try files.withReceipt(file) { data in
                    guard Receipt.id(for: data) == id else { throw Failure.unsafe }
                    let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                    if let allowed, receipt.relative.count != 1 || receipt.relative.first?.utf16.elementsEqual(allowed.utf16) != true {
                        if consume { throw Failure.unsafe }
                        return (nil, false)
                    }
                    let location = slot.appendingPathComponent(complete ? "item" : "removing", isDirectory: receipt.source.directory)
                    guard try files.identity(of: location) == receipt.source else { throw Failure.unsafe }
                    let item = Item(id: id, original: try original(receipt), location: location,
                                    date: receipt.date, canRestore: complete && receipt.deskContext?.manualReason == nil,
                                    sizeBytes: includeSizes ? files.size(location, matching: receipt.source) : nil,
                                    deskContext: receipt.deskContext)
                    return (try perform(item, receipt), consume)
                }
                return (directory, value)
            }
            if consume, result != nil { try? files.removeEmptyDirectory(slot, matching: directory) }
            return result
        }
    }

    /// After an older copy was recycled the same topic may have been opened
    /// under a shorter name. Both layouts share one logical slot. A reservation
    /// without a folder is not occupied and must still allow the legacy restore.
    private func requireVacant(_ destination: URL, receipt: Receipt) throws {
        guard try files.entry(at: destination) == nil else { throw Failure.occupied }
        guard case .application = scope else { return }
        let parts = receipt.relative
        guard (parts.count == 2 && parts[0] == "flows") ||
                (parts.count == 3 && parts[0] == "desk" && ["copies", "rounds"].contains(parts[1])) else { return }
        let name = destination.lastPathComponent
        let owner: UUID
        if let legacy = UUID(uuidString: name) {
            owner = legacy
        } else {
            // Retained snapshots have separate names and can coexist with the active round.
            guard WorkspacePaths.short(name) else { return }
            guard let recorded = receipt.owners.last else { throw Failure.unsafe }
            owner = recorded
        }
        do {
            let current = try WorkspacePaths.resolve(destination.deletingLastPathComponent(), owner)
            guard try files.entry(at: current) == nil else { throw Failure.occupied }
        } catch is WorkspaceError {
            // An unowned short folder or a malformed reservation is not free.
            throw Failure.unsafe
        }
    }

    package func restore(_ id: UUID) throws {
        do {
            let restored: Void? = try access(id, consume: true) { item, receipt in
                guard item.canRestore else { throw Failure.incomplete }
                try files.withDirectory(item.original.deletingLastPathComponent(), under: trustedRoot) { parent in
                    guard parent == receipt.parent else { throw Failure.unsafe }
                    try requireVacant(item.original, receipt: receipt)
                    try withOwners(receipt.relative) { owners in
                        guard owners == receipt.owners else { throw Failure.unsafe }
                        try files.checkReaders(item.location)
                        try files.move(item.location, to: item.original, matching: receipt.source)
                    }
                }
            }
            guard restored != nil else { throw Failure.missing }
        } catch { throw WindowsRecycleFiles.failure(error) }
    }

    /// Only the separate, confirmed permanent action enters this method.
    /// Once cleanup starts an interruption may leave a partial tree. Mark it
    /// by renaming first, so reopening permits retry but never partial restore.
    package func remove(_ id: UUID) throws {
        do {
            let removed: Void? = try access(id, consume: true) { item, receipt in
                let target = item.location.deletingLastPathComponent()
                    .appendingPathComponent("removing", isDirectory: receipt.source.directory)
                try files.checkReaders(item.location)
                if item.isWhole { try files.move(item.location, to: target, matching: receipt.source) }
                do { try files.erase(target, matching: receipt.source) }
                catch { throw Failure.incomplete }
            }
            guard removed != nil else { throw Failure.missing }
        } catch { throw WindowsRecycleFiles.failure(error) }
    }
}
#endif
