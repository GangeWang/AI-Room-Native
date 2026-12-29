import AIROOMFiles
import Foundation

/// Private copies follow the platform policy. A command room uses a separate
/// on-volume bin inside its WIP area for its own worktree, never the repository.
enum WorkspaceRecyclePolicy: Equatable {
    case system, suppliedByHost, application

    static var current: Self {
        #if os(Windows)
        .application
        #elseif os(macOS)
        .system
        #else
        .suppliedByHost
        #endif
    }

    static func desk(in root: URL) throws -> DeskWorkspace {
        let directory = root.appendingPathComponent("desk", isDirectory: true)
        #if os(Windows)
        if current == .application {
            let bin = WorkspaceRecycleBin(root: root)
            let desk = try DeskWorkspace(root: directory, copies: WorkspaceCopies(),
                                         checkTrash: checkReaders, trashSnapshot: { try move($0, to: bin) })
            desk.prepareRecycle = { topic, explicitDiscard in
                // Capture before either half moves. Only an actual, active move
                // needs this evidence. Empty topics and detached snapshots may
                // still be cleaned up if the original is no longer available.
                let captured = Result {
                    try WindowsDeskRecycleContext.capture(topic, root: root, explicitDiscard: explicitDiscard)
                }
                return { item in
                    if let inactive = try WindowsDeskRecycleContext.inactiveSnapshot(item, root: root) {
                        return try move(item, to: bin, context: inactive)
                    }
                    guard case let .success(context) = captured else {
                        // clearSnapshots may mark an old snapshot inactive when
                        // a verified clean copy has already left. Never issue a
                        // successful move without a restorable source record.
                        throw WindowsRecycleFailure(reason: .unavailable, path: PathRules.windows.native(item.path))
                    }
                    return try move(item, to: bin, context: context)
                }
            }
            return desk
        }
        #endif
        return try DeskWorkspace(root: directory)
    }

    #if os(Windows)
    /// A card or a receipt must never turn a project source, an attachment
    /// or an arbitrary path inside a work folder into a recycle candidate.
    static func allows(_ item: URL, under root: URL) -> Bool {
        let rules = PathRules.windows
        guard let relative = rules.relative(item.path.replacingOccurrences(of: "\\", with: "/"),
                                            to: root.path.replacingOccurrences(of: "\\", with: "/")),
              let names = try? WorkspaceRoot.pathComponents(relative), names.count >= 2 else { return false }
        func uuid(_ s: String) -> Bool { UUID(uuidString: s)?.uuidString == s.uppercased() }
        func key(_ s: String) -> Bool { uuid(s) || WorkspacePaths.short(s) }
        func transaction(_ name: String) -> Bool {
            name.hasPrefix("transaction-") && uuid(String(name.dropFirst("transaction-".count)))
        }
        func write(_ name: String) -> Bool {
            ["write-back.json", "baseline-previous", "baseline-next"].contains(name) || transaction(name)
        }
        switch names[0] {
        case "command-rooms":
            return names.count == 2 && names[1].hasSuffix(".git") && uuid(String(names[1].dropLast(4)))
        case "desk":
            guard names.count == 3 || names.count == 4 else { return false }
            if names[1] == "copies" { return key(names[2]) && (names.count == 3 || write(names[3])) }
            guard names[1] == "rounds" else { return false }
            if names.count == 3 { return key(names[2]) || retained(names[2]) }
            return key(names[2]) && (["undo.json", "undo-expected"].contains(names[3]) || transaction(names[3]))
        case "flows":
            guard key(names[1]) else { return false }
            if names.count == 2 { return true }
            return names.count == 5 && names[2] == (uuid(names[1]) ? "rounds" : "r") && key(names[3]) && write(names[4])
        default: return false
        }
    }

    static func retained(_ name: String) -> Bool {
        if name.hasPrefix("retained-") {
            let suffix = name.dropFirst("retained-".count)
            return suffix.count == 73 && suffix.dropFirst(36).first == "-" &&
                UUID(uuidString: String(suffix.prefix(36))) != nil && UUID(uuidString: String(suffix.suffix(36))) != nil
        }
        let words = name.split(separator: "-", omittingEmptySubsequences: false)
        return words.count == 3 && words[0] == "keep" && WorkspacePaths.short(String(words[1]))
            && words[2].count == 12 && WorkspacePaths.short(String(words[2]))
    }

    static func checkReaders(_ folder: URL) throws {
        let files = TransactionFiles()
        guard let identity = try files.entry(at: folder) else { throw WorkspaceError.missing(folder.path) }
        if files.hasSharingConflict(at: folder, matching: identity) {
            throw WindowsRecycleFailure(reason: .inUse, path: PathRules.windows.native(folder.path))
        }
    }

    static func move(_ item: URL, to bin: WorkspaceRecycleBin, context: WindowsDeskRecycleContext? = nil) throws -> URL {
        let files = TransactionFiles()
        guard let original = try files.entry(at: item) else { throw WorkspaceError.missing(item.path) }
        return try withFailurePath(item, matching: original) { try bin.move(item, matching: original, deskContext: context) }
    }

    static func withFailurePath<T>(_ item: URL, matching original: TransactionFiles.Entry,
                                   _ operation: () throws -> T) throws -> T {
        let files = TransactionFiles()
        do { return try operation() }
        catch let error as WorkspaceRecycleBin.Failure {
            let path = PathRules.windows.native(item.path)
            guard try files.entry(at: item) == original else {
                throw WindowsRecycleFailure(reason: .unconfirmed, path: path)
            }
            if error == .busy || files.hasSharingConflict(at: item, matching: original) {
                throw WindowsRecycleFailure(reason: .inUse, path: path)
            }
            if error == .unsafe || error == .missing {
                throw WindowsRecycleFailure(reason: .unconfirmed, path: path)
            }
            throw WindowsRecycleFailure(reason: error == .denied ? .accessDenied : .unavailable, path: path)
        }
    }
    #endif
}
