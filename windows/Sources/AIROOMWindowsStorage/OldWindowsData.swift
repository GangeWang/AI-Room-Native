import AIROOMCore
import AIROOMCrypto
import AIROOMFiles
import Foundation

public enum OldWindowsDataError: Error, Equatable {
    /// The old app's data does not open or is not what it should be.
    case unreadable(String)
    /// A part of the old data did not arrive whole. Nothing was put in place.
    case incomplete(String)
    /// The old app saved something in the meantime: it is still running.
    case changedMeanwhile
    /// The new folder already holds work. It is never replaced.
    case destinationInUse
}

/// The data of the .NET app, brought into a new folder for this one. The old
/// folders are only read. Everything is prepared aside and checked first; the
/// saved state goes in last, so a move that was cut off counts as not begun.
public struct OldWindowsData: Sendable {
    public struct Report: Codable, Equatable, Sendable {
        public var topics = 0, messages = 0, members = 0, memories = 0, rooms = 0, roundtables = 0, projects = 0, schedules = 0
        /// `unreadable`: there, but not in a form that opens. `missing`: mentioned, but not in the old folder.
        public var attachments = 0, unreadableAttachments = 0, missingAttachments = 0
        public var memberFolders = 0, deskCopies = 0, projectCopies = 0
        /// They stay with the old app: its backups open only there.
        public var backupsLeftBehind = 0
        /// Schedules and idle chat were on and are now paused, so that both apps cannot fire them.
        public var paused = false
        public var notCarried: [String] = []
    }
    public enum Step: String, Codable, Sendable { case state, attachments, folders, checking }

    private let data: URL, desk: URL
    private static let staging = ".from-old-app", abandoned = "abandoned-move-"
    private static let pieces = ["attachments", "desk", "flows", DeviceKeyProtector.spareName, DeviceKeyProtector.fileName]
    private static let magic = Data("AIROOM1\n".utf8)

    /// `data` holds the state, its key, attachments and projects, `desk` the members' folders.
    public init(data: URL, desk: URL) { self.data = data; self.desk = desk }

    /// Where the .NET app keeps them for the current account.
    public static func ofThisAccount(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> OldWindowsData? {
        guard let roaming = environment["APPDATA"], let local = environment["LOCALAPPDATA"] else { return nil }
        return OldWindowsData(data: URL(fileURLWithPath: roaming, isDirectory: true).appendingPathComponent("AIROOMNative", isDirectory: true),
                              desk: URL(fileURLWithPath: local, isDirectory: true).appendingPathComponent("AIROOMNative/desk", isDirectory: true))
    }

    public var exists: Bool { savedState != nil }

    private var savedState: URL? {
        ["state.aesgcm", "state.json"].map(data.appendingPathComponent).first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Whether a folder holds nothing but what a move puts there.
    private static func holdsOnlyAMove(_ root: URL) throws -> Bool {
        let known = Set(pieces + [staging, ".airoom-host.lock", ".airoom-material.lock"])
        return try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { known.contains($0) || $0.hasPrefix(abandoned) }
    }

    /// Takes away what a move that was cut off left, so the folder is new again. It goes to the
    /// Recycle Bin: should it be the owner's work after all, it can come back. Without a bin, or
    /// when it does not fit, it stays in the folder under another name. Returns that place, if any.
    @discardableResult
    public static func abandon(in root: URL, trash: (URL) throws -> Void = { _ = try SystemTrash().move($0) }) throws -> URL? {
        guard isUnfinished(in: root), try holdsOnlyAMove(root) else { throw OldWindowsDataError.destinationInUse }
        let files = FileManager.default, kept = root.appendingPathComponent(abandoned + "\(UUID())", isDirectory: true)
        // The marker goes last: until then the folder still counts as half done.
        for piece in pieces + [staging] {
            let item = root.appendingPathComponent(piece)
            guard files.fileExists(atPath: item.path) else { continue }
            do { try trash(item) } catch {
                try files.createDirectory(at: kept, withIntermediateDirectories: true)
                try files.moveItem(at: item, to: kept.appendingPathComponent(piece))
            }
        }
        return files.fileExists(atPath: kept.path) ? kept : nil
    }

    /// Clears what is left beside data that is in place. Call it before the folder is used: later,
    /// without its saved state, the folder would look like one that was never filled.
    public static func tidy(_ root: URL) {
        let aside = root.appendingPathComponent(staging)
        guard FileManager.default.fileExists(atPath: aside.path), !isUnfinished(in: root) else { return }
        _ = try? SystemTrash().move(aside)
    }

    /// Whether a move into this folder was cut off. Bring the data again before the folder is used.
    public static func isUnfinished(in root: URL) -> Bool {
        let files = FileManager.default
        return files.fileExists(atPath: root.appendingPathComponent(staging).path)
            && !files.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path)
    }

    /// Call it with the new folder's `DataFolderLock` held.
    @MainActor public func bring(into root: URL, step: (Step) -> Void = { _ in }) throws -> Report {
        let files = FileManager.default, copies = WorkspaceCopies()
        let aside = root.appendingPathComponent(Self.staging, isDirectory: true), state = root.appendingPathComponent("state.aesgcm")
        guard !files.fileExists(atPath: state.path) else { throw OldWindowsDataError.destinationInUse }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        if files.fileExists(atPath: aside.path) { try Self.abandon(in: root) }
        guard try files.contentsOfDirectory(atPath: root.path).allSatisfy({ !Self.pieces.contains($0) }) else { throw OldWindowsDataError.destinationInUse }

        step(.state)
        guard let source = savedState else { throw OldWindowsDataError.unreadable("state") }
        let sealed = try Data(contentsOf: source), key = try oldKey()
        let old = try OldAppState(Self.open(sealed, key))
        var saved = old.state, report = Report()
        report.notCarried = old.notCarried
        report.paused = StateRecovery.prepareRestored(&saved)
        report.count(saved)
        let store = try LocalStateStore(root: aside, protector: DeviceKeyProtector(root: aside), exportCrypto: nil)

        step(.attachments)
        let stored = try attachments()
        report.missingAttachments = old.attachments.subtracting(stored.map(\.0)).count
        for (id, file) in stored {
            // A file another program holds would be lost for good: only what is read counts as damaged.
            let bytes: Data
            do { bytes = try Data(contentsOf: file) } catch { throw OldWindowsDataError.unreadable("attachments") }
            // One that the old app could not open either must not keep the rest from moving.
            guard let content = try? Self.open(bytes, key) else { report.unreadableAttachments += 1; continue }
            try store.storeAttachment(content, id: id)
            guard try store.loadAttachment(id: id) == content else { throw OldWindowsDataError.incomplete("attachments") }
            report.attachments += 1
        }

        step(.folders)
        report.memberFolders = try copy(desk.appendingPathComponent("members"), to: aside.appendingPathComponent("desk/members"), copies)
        report.deskCopies = try copy(desk.appendingPathComponent("copies"), to: aside.appendingPathComponent("desk/copies"), copies, byID: true)
        _ = try copy(desk.appendingPathComponent("rounds"), to: aside.appendingPathComponent("desk/rounds"), copies, byID: true)
        for project in try folders(in: data.appendingPathComponent("flows")) {
            guard let id = UUID(uuidString: project) else { continue }
            for part in ["rounds", "tasks"] {
                _ = try copy(data.appendingPathComponent("flows/\(project)/\(part)"), to: aside.appendingPathComponent("flows/\(id.uuidString)/\(part)"), copies, byID: true)
            }
            report.projectCopies += 1
        }
        report.backupsLeftBehind = ((try? files.contentsOfDirectory(atPath: data.appendingPathComponent("backups").path)) ?? [])
            .filter { $0.hasPrefix("AIROOM-backup-") }.count

        step(.checking)
        try store.save(saved)
        guard try store.load() == saved else { throw OldWindowsDataError.incomplete("state") }
        guard try Data(contentsOf: source) == sealed else { throw OldWindowsDataError.changedMeanwhile }
        for piece in Self.pieces where files.fileExists(atPath: aside.appendingPathComponent(piece).path) {
            try copies.move(aside.appendingPathComponent(piece), to: root.appendingPathComponent(piece))
        }
        try FilePublication.publish(aside.appendingPathComponent("state.aesgcm"), to: state)
        // Under another name it can never be taken for a move that was cut off.
        let rest = root.appendingPathComponent(".moved-\(UUID())", isDirectory: true)
        if (try? copies.move(aside, to: rest)) != nil { try? copies.remove(rest) }
        return report
    }

    /// Nil for data from before the old app encrypted it.
    private func oldKey() throws -> Data? {
        let file = data.appendingPathComponent("key.bin")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do { return try AccountSecret.unwrapKey(Data(contentsOf: file)) }
        catch { throw OldWindowsDataError.unreadable("key") }
    }

    private static func open(_ data: Data, _ key: Data?) throws -> Data {
        guard data.starts(with: magic) else { return data }
        guard let key, let content = try? AuthenticatedCipher.openCombined(Data(data.dropFirst(magic.count)), key: key) else {
            throw OldWindowsDataError.unreadable("sealed")
        }
        return content
    }

    private func attachments() throws -> [(UUID, URL)] {
        let folder = data.appendingPathComponent("attachments", isDirectory: true), files = FileManager.default
        guard files.fileExists(atPath: folder.path) else { return [] }
        let found: [URL]
        do { found = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
        catch { throw OldWindowsDataError.unreadable("attachments") }
        return found.compactMap { file in
            file.pathExtension == "aesgcm" ? UUID(uuidString: file.deletingPathExtension().lastPathComponent).map { ($0, file) } : nil
        }
    }

    private func folders(in folder: URL) throws -> [String] {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.path) else { return [] }
        return try files.contentsOfDirectory(atPath: folder.path).filter {
            try TransactionFiles().entry(at: folder.appendingPathComponent($0))?.kind == .directory
        }
    }

    /// The old app wrote ids in small letters, the core compares them in capitals.
    private func copy(_ source: URL, to destination: URL, _ copies: WorkspaceCopies, byID: Bool = false) throws -> Int {
        let names = try folders(in: source).compactMap { name in byID ? UUID(uuidString: name).map { (name, $0.uuidString) } : (name, name) }
        guard !names.isEmpty else { return 0 }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for (old, new) in names { try copies.copy(source.appendingPathComponent(old), to: destination.appendingPathComponent(new)) }
        return names.count
    }
}

private extension OldWindowsData.Report {
    mutating func count(_ state: SavedState) {
        topics = state.conversations.count
        messages = state.conversations.reduce(0) { $0 + $1.messages.count }
        members = state.members.count
        memories = state.members.reduce(0) { $0 + $1.memories.count }
        rooms = state.rooms.count
        roundtables = state.roundtables.count + state.roundtableTopics.count
        projects = state.projects.count + state.projectFlows.count
        schedules = state.schedules.count
    }
}
