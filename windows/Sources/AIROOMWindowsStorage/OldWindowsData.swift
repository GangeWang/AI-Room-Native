import AIROOMCore
import AIROOMCrypto
import AIROOMFiles
import Foundation
import struct Foundation.UUID
import WinSDK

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

    private let data: URL, desk: URL, localRoot: URL
    private static let staging = ".from-old-app"
    fileprivate static let abandoned = "abandoned-move-"
    private static let keyNames = [DeviceKeyProtector.spareName, DeviceKeyProtector.fileName]
    private static let pieces = ["attachments", "desk", "flows"] + keyNames
    private static let magic = Data("AIROOM1\n".utf8)

    /// `data` holds the state, its key, attachments and projects, `desk` the members' folders.
    public init(data: URL, desk: URL) {
        self.data = data
        self.desk = desk
        let local = desk.deletingLastPathComponent()
        localRoot = local.lastPathComponent.lowercased() == "airoomnative" ? local : desk
    }

    /// Where the .NET app keeps them for the current account.
    public static func ofThisAccount(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> OldWindowsData? {
        guard let roaming = environment["APPDATA"], let local = environment["LOCALAPPDATA"] else { return nil }
        return OldWindowsData(data: URL(fileURLWithPath: roaming, isDirectory: true).appendingPathComponent("AIROOMNative", isDirectory: true),
                              desk: URL(fileURLWithPath: local, isDirectory: true).appendingPathComponent("AIROOMNative/desk", isDirectory: true))
    }

    public var exists: Bool { savedState != nil }

    /// Resolve local names before taking a lock. Even the lock file must stay
    /// out of the old installation, including when reached through a junction.
    package static func destination(_ path: String, outside old: OldWindowsData?) throws -> URL {
        let rules = PathRules.windows
        guard let (drive, names) = rules.rooted(path), !drive.hasPrefix("//"),
              !names.isEmpty, names.allSatisfy(rules.isPlainName),
              let place = WindowsLandingPath.of(path), !place.hasPrefix("//"),
              let (_, resolved) = rules.rooted(place), !resolved.isEmpty else {
            throw OldWindowsDataError.destinationInUse
        }
        let root = URL(fileURLWithPath: place, isDirectory: true)
        try old?.requireSeparateDestination(root)
        return root
    }

    private func requireSeparateDestination(_ root: URL) throws {
        let copies = WorkspaceCopies()
        guard !copies.overlaps(root, data), !copies.overlaps(root, localRoot) else {
            throw OldWindowsDataError.destinationInUse
        }
    }

    private var savedState: URL? {
        ["state.aesgcm", "state.json"].map(data.appendingPathComponent).first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Only lock files and set-aside remnants may predate a fresh move.
    /// In particular state.json and backups are work even without state.aesgcm.
    package static func isNew(_ root: URL) throws -> Bool {
        guard let entry = try TransactionFiles().entry(at: root) else { return true }
        return try entry.kind == .directory && holdsOnlyAMove(root, allowing: [])
    }

    private static func holdsOnlyAMove(_ root: URL, allowing parts: [String]) throws -> Bool {
        let allowed = Set(parts + [".airoom-host.lock", ".airoom-material.lock"])
        return try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy {
            let name = $0.lowercased()
            return allowed.contains(name) || name.hasPrefix(abandoned)
        }
    }

    /// Takes away what a move that was cut off left, so the folder is new again. It goes to the
    /// Recycle Bin: should it be the owner's work after all, it can come back. Without a bin, or
    /// when it does not fit, it stays in the folder under another name. Returns that place, if any.
    @discardableResult
    public static func abandon(in root: URL, trash: (URL) throws -> Void = { _ = try SystemTrash().move($0) }) throws -> URL? {
        guard isUnfinished(in: root), try holdsOnlyAMove(root, allowing: pieces + [staging]),
              try TransactionFiles().entry(at: root.appendingPathComponent(staging))?.kind == .directory else {
            throw OldWindowsDataError.destinationInUse
        }
        let files = TransactionFiles(), kept = root.appendingPathComponent(abandoned + "\(UUID())", isDirectory: true)
        let pin = try WorkspaceRoot(root)
        defer { withExtendedLifetime(pin) {} }
        // Take the list once. A writer can add or replace a part while another
        // is in the Recycle Bin. Never move a newcomer just because its name fits.
        let initial = try (pieces + [staging]).map { name in
            let item = root.appendingPathComponent(name)
            let entry = try files.entry(at: item)
            let kind: TransactionFiles.Entry.Kind = keyNames.contains(name) ? .regular : .directory
            if let entry, entry.kind != kind { throw OldWindowsDataError.destinationInUse }
            return (item, entry)
        }
        var fallback: WorkspaceRoot?
        defer { withExtendedLifetime(fallback) {} }
        for (item, expected) in initial {
            guard try files.entry(at: item) == expected else { throw OldWindowsDataError.destinationInUse }
            guard expected != nil else { continue }
            guard isUnfinished(in: root), try holdsOnlyAMove(root, allowing: pieces + [staging]) else {
                throw OldWindowsDataError.destinationInUse
            }
            do { try trash(item) } catch {
                guard try files.entry(at: item) == expected else { throw OldWindowsDataError.destinationInUse }
                if fallback == nil {
                    try files.createPrivateDirectory(kept)
                    fallback = try WorkspaceRoot(kept)
                }
                try FileManager.default.moveItem(at: item, to: kept.appendingPathComponent(item.lastPathComponent))
            }
        }
        return fallback == nil ? nil : kept
    }

    /// Before opening the store, detach a finished move or preserve proof that
    /// it finished. A later save can replace the published file's identity.
    @discardableResult
    public static func tidy(_ root: URL) -> Bool {
        tidy(root) { _ = try SystemTrash().move($0) }
    }

    @discardableResult
    static func tidy(_ root: URL, trash: (URL) throws -> Void) -> Bool {
        let aside = root.appendingPathComponent(staging)
        let files = TransactionFiles()
        do {
            guard let marker = try files.entry(at: aside) else { return true }
            guard marker.kind == .directory, !isUnfinished(in: root) else { return false }
            try? trash(aside)
            // A recycler can have moved the directory even if it reported an error.
            guard let remaining = try files.entry(at: aside) else { return true }
            guard remaining == marker, !isUnfinished(in: root) else { return false }
            let kept = root.appendingPathComponent(abandoned + "\(UUID())", isDirectory: true)
            try? FileManager.default.moveItem(at: aside, to: kept)
            guard let held = try files.entry(at: aside) else { return true }
            guard held == marker else { return false }
            let link = aside.appendingPathComponent("state.aesgcm")
            guard let pending = try files.entry(at: link) else { return !isUnfinished(in: root) }
            // Keep the names pinned through the identity check and exclusive
            // creation. Never grant a receipt just because two files open.
            let saved = root.appendingPathComponent("state.aesgcm")
            let leases = try [link, saved].map(WorkspaceRoot.ReadLease.init)
            defer { withExtendedLifetime(leases) {} }
            guard try files.entry(at: aside) == marker, try files.entry(at: link) == pending else { return false }
            let receipt = try publication(in: root, marker: marker, link: pending)
            if let proof = try files.entry(at: receipt) { return proof.kind == .regular }
            guard try files.entry(at: saved) == pending else { return false }
            try files.writeNew(Data(), to: receipt)
            return try files.entry(at: receipt)?.kind == .regular
        } catch { return false }
    }

    /// A scanner can deny both recycling and renaming the marker. The receipt
    /// belongs to this root, this marker and this precise staging link. Copying
    /// one to a different move (or replacing the link) cannot vouch for it.
    private static func publication(in root: URL, marker: TransactionFiles.Entry,
                                    link: TransactionFiles.Entry) throws -> URL {
        guard let parent = try TransactionFiles().entry(at: root), parent.kind == .directory,
              link.kind == .regular else { throw OldWindowsDataError.destinationInUse }
        let ids = [parent, marker, link].flatMap { [$0.volume, $0.upperNumber, $0.number] }
        let name = ".published-" + ids.map { String($0, radix: 16) }.joined(separator: "-")
        return root.appendingPathComponent(staging).appendingPathComponent(name)
    }

    /// Whether a move into this folder was cut off. Bring the data again before the folder is used.
    public static func isUnfinished(in root: URL) -> Bool {
        let aside = root.appendingPathComponent(staging)
        let files = TransactionFiles()
        do {
            guard let marker = try files.entry(at: aside) else { return false }
            guard marker.kind == .directory,
                  let state = try files.entry(at: root.appendingPathComponent("state.aesgcm")),
                  state.kind == .regular else { return true }
            // An interrupted publication and another writer's file must not be
            // mistaken for a successful move. Prove the link directly or by
            // its receipt from a startup that saw both names pinned together.
            if let pending = try files.entry(at: aside.appendingPathComponent("state.aesgcm")) {
                if pending == state { return false }
                let receipt = try publication(in: root, marker: marker, link: pending)
                return try files.entry(at: receipt)?.kind != .regular
            }
            // Earlier versions moved the state instead of linking it. None of
            // the pieces can still be in staging after that move succeeded.
            return try pieces.contains { try files.entry(at: aside.appendingPathComponent($0)) != nil }
        } catch { return true }
    }

    /// Call it with the new folder's `DataFolderLock` held.
    @MainActor public func bring(into root: URL, step: (Step) -> Void = { _ in }) throws -> Report {
        try bring(trash: { _ = try SystemTrash().move($0) }, into: root, step: step)
    }

    @MainActor func bring(trash: (URL) throws -> Void, into root: URL, step: (Step) -> Void = { _ in }) throws -> Report {
        let files = FileManager.default
        let aside = root.appendingPathComponent(Self.staging, isDirectory: true), state = root.appendingPathComponent("state.aesgcm")
        try requireSeparateDestination(root)
        guard !files.fileExists(atPath: state.path) else { throw OldWindowsDataError.destinationInUse }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let pin = try WorkspaceRoot(root)
        defer { withExtendedLifetime(pin) {} }
        if files.fileExists(atPath: aside.path) { try Self.abandon(in: root, trash: trash) }
        guard try Self.isNew(root) else { throw OldWindowsDataError.destinationInUse }

        var report = Report()
        let pending = try prepare(in: aside, step: step, report: &report)
        pending.clean()
        return report
    }

    @MainActor private func prepare(in marker: URL, step: (Step) -> Void, report: inout Report) throws -> MoveRemainder {
        step(.state)
        guard try isDirectory(data), let source = savedState else { throw OldWindowsDataError.unreadable("state") }
        let sealed = try WorkspaceRoot.readRegularFile(source).data, key = try oldKey()
        let old = try OldAppState(Self.open(sealed, key))
        var saved = old.state
        report.notCarried = old.notCarried
        report.paused = StateRecovery.prepareRestored(&saved)
        report.count(saved)

        // The fixed marker is also used by older hosts after a crash. Never
        // reuse it as a writable store when another process can put files there.
        let files = TransactionFiles(), copies = WorkspaceCopies()
        let root = marker.deletingLastPathComponent()
        guard try files.entry(at: marker) == nil else { throw OldWindowsDataError.destinationInUse }
        try files.createPrivateDirectory(marker)
        let markerPin = try WorkspaceRoot(marker)
        defer { withExtendedLifetime(markerPin) {} }
        guard try files.children(of: marker).isEmpty else { throw OldWindowsDataError.destinationInUse }
        let protector = try DeviceKeyProtector(root: marker)
        let keys = Self.keyNames
        let leases = try keys.map { try WorkspaceRoot.ReadLease(marker.appendingPathComponent($0)) }
        defer { withExtendedLifetime(leases) {} }
        let aside = marker.appendingPathComponent("prepared-\(UUID())", isDirectory: true)
        try files.createPrivateDirectory(aside)
        let storePin = try WorkspaceRoot(aside)
        defer { withExtendedLifetime(storePin) {} }
        let store = try LocalStateStore(root: aside, protector: protector, exportCrypto: nil)
        let markerEntries = try MoveRemainder.contents(marker)
        guard Set(markerEntries.keys) == Set(keys + [aside.lastPathComponent]) else { throw OldWindowsDataError.destinationInUse }
        func advance(_ phase: Step, expecting names: Set<String>) throws {
            let before = try MoveRemainder.contents(aside)
            guard Set(before.keys) == names else { throw OldWindowsDataError.destinationInUse }
            step(phase)
            guard try MoveRemainder.contents(marker) == markerEntries, try MoveRemainder.contents(aside) == before else {
                throw OldWindowsDataError.destinationInUse
            }
        }

        try advance(.attachments, expecting: [])
        // Every attachment operation can now take the material lock. Create
        // our own empty file before the first call. Share reads and writes
        // with the store, but pin the name until publication. The store alone
        // takes the byte lock. Close this handle before MoveRemainder.clean.
        let lock = aside.appendingPathComponent(".airoom-material.lock")
        guard let path = try WindowsLandingPath.extended(lock) else { throw OldWindowsDataError.destinationInUse }
        let pin = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                        nil, DWORD(CREATE_NEW), DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let pin, pin != INVALID_HANDLE_VALUE else { throw OldWindowsDataError.destinationInUse }
        defer { CloseHandle(pin) }
        guard FlushFileBuffers(pin) else { throw OldWindowsDataError.destinationInUse }
        let lockID = try MoveRemainder.identity(lock)
        let stored = try attachments()
        report.missingAttachments = old.attachments.subtracting(stored.map(\.0)).count
        for (id, file) in stored {
            // A file another program holds would be lost for good: only what is read counts as damaged.
            let bytes: Data
            do { bytes = try WorkspaceRoot.readRegularFile(file).data } catch { throw OldWindowsDataError.unreadable("attachments") }
            // One that the old app could not open either must not keep the rest from moving.
            guard let content = try? Self.open(bytes, key) else { report.unreadableAttachments += 1; continue }
            let destination = aside.appendingPathComponent("attachments/\(id.uuidString).aesgcm")
            guard try files.entry(at: destination) == nil else { throw OldWindowsDataError.destinationInUse }
            try store.storeAttachment(content, id: id)
            guard try store.loadAttachment(id: id) == content else { throw OldWindowsDataError.incomplete("attachments") }
            report.attachments += 1
        }

        var installed: Set<String> = report.attachments == 0 ? [] : ["attachments"]
        try advance(.folders, expecting: installed.union([lock.lastPathComponent]))
        if try isDirectory(localRoot) && isDirectory(desk) {
            report.memberFolders = try copy(desk.appendingPathComponent("members"), to: aside.appendingPathComponent("desk/members"), copies)
            report.deskCopies = try copy(desk.appendingPathComponent("copies"), to: aside.appendingPathComponent("desk/copies"), copies, byID: true)
            let rounds = try copy(desk.appendingPathComponent("rounds"), to: aside.appendingPathComponent("desk/rounds"), copies, byID: true)
            if report.memberFolders + report.deskCopies + rounds > 0 { installed.insert("desk") }
        }
        for project in try folders(in: data.appendingPathComponent("flows")) {
            guard let id = UUID(uuidString: project) else { continue }
            for part in ["rounds", "tasks"] {
                let count = try copy(data.appendingPathComponent("flows/\(project)/\(part)"), to: aside.appendingPathComponent("flows/\(id.uuidString)/\(part)"), copies, byID: true)
                if count > 0 { installed.insert("flows") }
            }
            report.projectCopies += 1
        }
        let backups = data.appendingPathComponent("backups")
        if try isDirectory(backups) {
            report.backupsLeftBehind = try FileManager.default.contentsOfDirectory(atPath: backups.path)
                .filter { $0.lowercased().hasPrefix("airoom-backup-") }.count
        }

        try advance(.checking, expecting: installed.union([lock.lastPathComponent]))
        try MoveRemainder.requireEmptyLock(pin)
        let state = root.appendingPathComponent("state.aesgcm")
        let prepared = aside.appendingPathComponent("state.aesgcm")
        let staged = marker.appendingPathComponent("state.aesgcm")
        try store.save(saved)
        let checked = try WorkspaceRoot.ReadLease(prepared)
        defer { withExtendedLifetime(checked) {} }
        guard try store.load() == saved else { throw OldWindowsDataError.incomplete("state") }
        guard savedState == source, try WorkspaceRoot.readRegularFile(source).data == sealed else {
            throw OldWindowsDataError.changedMeanwhile
        }
        let preparedEntries = try MoveRemainder.contents(aside)
        try MoveRemainder.requireEmptyLock(pin)
        guard Set(preparedEntries.keys) == installed.union([lock.lastPathComponent, prepared.lastPathComponent]),
              preparedEntries[lock.lastPathComponent] == lockID, try MoveRemainder.contents(marker) == markerEntries else {
            throw OldWindowsDataError.destinationInUse
        }
        // Keep the old marker and the same state identity used to recognize
        // a completed publication after an interruption.
        let receipt = try MoveRemainder(marker: marker, work: aside, lock: lockID, state: MoveRemainder.identity(prepared),
                                        keys: keys.map { ($0, try MoveRemainder.identity(marker.appendingPathComponent($0))) })
        try files.linkExclusive(from: prepared, to: staged)
        guard try Self.holdsOnlyAMove(root, allowing: [Self.staging]) else { throw OldWindowsDataError.destinationInUse }
        for piece in Self.pieces where installed.contains(piece) {
            let item = aside.appendingPathComponent(piece)
            guard try files.entry(at: item) == preparedEntries[piece] else { throw OldWindowsDataError.destinationInUse }
            try copies.move(item, to: root.appendingPathComponent(piece))
        }
        // Source leases remain live while each name is linked exclusively.
        // The saved state is the final publication. No cleanup owns it.
        for key in keys {
            try files.linkExclusive(from: marker.appendingPathComponent(key), to: root.appendingPathComponent(key))
        }
        guard try files.entry(at: root.appendingPathComponent("state.json")) == nil else {
            throw OldWindowsDataError.destinationInUse
        }
        do { try files.linkExclusive(from: staged, to: state) }
        catch {
            if try files.entry(at: state) != nil { throw OldWindowsDataError.destinationInUse }
            throw error
        }
        return receipt
    }

    /// Nil for data from before the old app encrypted it.
    private func oldKey() throws -> Data? {
        let file = data.appendingPathComponent("key.bin")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do { return try AccountSecret.unwrapKey(WorkspaceRoot.readRegularFile(file).data) }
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
        guard try isDirectory(folder) else { return [] }
        let found: [URL]
        do { found = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
        catch { throw OldWindowsDataError.unreadable("attachments") }
        return found.compactMap { file in
            file.pathExtension.lowercased() == "aesgcm" ? UUID(uuidString: file.deletingPathExtension().lastPathComponent).map { ($0, file) } : nil
        }
    }

    /// App-managed containers are real folders. A junction here must neither be
    /// followed outside the old installation nor silently dropped from a move.
    private func isDirectory(_ folder: URL) throws -> Bool {
        guard let entry = try TransactionFiles().entry(at: folder) else { return false }
        guard entry.kind == .directory else { throw OldWindowsDataError.unreadable(folder.lastPathComponent) }
        return true
    }

    private func folders(in folder: URL) throws -> [String] {
        guard try isDirectory(folder) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { name in
            switch try TransactionFiles().entry(at: folder.appendingPathComponent(name))?.kind {
            case .directory: return true
            case .regular: return false
            case .other, nil: throw OldWindowsDataError.unreadable(folder.lastPathComponent)
            }
        }
    }

    /// The old app wrote ids in small letters, the core compares them in capitals.
    private func copy(_ source: URL, to destination: URL, _ copies: WorkspaceCopies, byID: Bool = false) throws -> Int {
        let names = try folders(in: source).compactMap { name in byID ? UUID(uuidString: name).map { (name, $0.uuidString) } : (name, name) }
        guard !names.isEmpty else { return 0 }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for (old, new) in names {
            let item = source.appendingPathComponent(old)
            // The first level under each id holds managed roots such as home,
            // work, and baseline. User-owned links deeper inside stay links.
            _ = try folders(in: item)
            try copies.copy(item, to: destination.appendingPathComponent(new))
        }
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

/// The success path only owns these exact names and identities. A newly
/// arrived file must never be removed by recursive staging-directory cleanup.
struct MoveRemainder {
    typealias Entry = TransactionFiles.Entry
    let marker, work: URL
    let markerID, workID, lock, state: Entry
    let keys: [(String, Entry)]

    init(marker: URL, work: URL, lock: Entry, state: Entry, keys: [(String, Entry)]) throws {
        self.marker = marker
        self.work = work
        markerID = try Self.identity(marker)
        workID = try Self.identity(work)
        self.lock = lock
        self.state = state
        self.keys = keys
    }

    static func identity(_ path: URL) throws -> Entry {
        guard let entry = try TransactionFiles().entry(at: path), entry.kind != .other else {
            throw OldWindowsDataError.destinationInUse
        }
        return entry
    }

    static func contents(_ directory: URL) throws -> [String: Entry] {
        var result: [String: Entry] = [:]
        for item in try TransactionFiles().children(of: directory) {
            guard result.updateValue(try identity(item), forKey: item.lastPathComponent) == nil else {
                throw OldWindowsDataError.destinationInUse
            }
        }
        return result
    }

    func clean() {
        let root = marker.deletingLastPathComponent()
        let saved = root.appendingPathComponent("state.aesgcm")
        do {
            try withExtendedLifetime(WorkspaceRoot(marker)) {
                guard try Self.identity(marker) == markerID else { throw OldWindowsDataError.destinationInUse }
                for (name, id) in keys {
                    try remove(marker.appendingPathComponent(name), id, alias: root.appendingPathComponent(name))
                }
                try withExtendedLifetime(WorkspaceRoot(work)) {
                    guard try Self.identity(work) == workID else { throw OldWindowsDataError.destinationInUse }
                    try remove(work.appendingPathComponent(".airoom-material.lock"), lock)
                    try remove(work.appendingPathComponent("state.aesgcm"), state, alias: saved)
                }
                try remove(work, workID)
                // Last: until all the pieces have gone, this link proves that
                // the current state and this marker belong to the same move.
                try remove(marker.appendingPathComponent("state.aesgcm"), state, alias: saved)
            }
            try remove(marker, markerID)
        } catch {
            // The published state is usable. Keep all remaining entries intact,
            // even if another process put them here after the final check.
            guard (try? Self.identity(marker)) == markerID else { return }
            let kept = root.appendingPathComponent(OldWindowsData.abandoned + "\(UUID())", isDirectory: true)
            try? FileManager.default.moveItem(at: marker, to: kept)
        }
    }

    private static func onlyDefaultStream(_ file: HANDLE, directory: Bool) throws -> Bool {
        var flags: DWORD = 0
        guard GetVolumeInformationByHandleW(file, nil, 0, nil, nil, &flags, nil, 0) else {
            throw OldWindowsDataError.destinationInUse
        }
        guard flags & DWORD(FILE_NAMED_STREAMS) != 0 else { return true }
        // FILE_STREAM_INFO starts with NextEntryOffset and StreamNameLength.
        // An ordinary directory has no data stream at all (ERROR_HANDLE_EOF).
        var result = [UInt64](repeating: 0, count: 16)
        let ok = result.withUnsafeMutableBytes {
            GetFileInformationByHandleEx(file, FileStreamInfo, $0.baseAddress, DWORD($0.count))
        }
        if directory { return !ok && GetLastError() == ERROR_HANDLE_EOF }
        let unnamedLength = UInt64("::$DATA".utf16.count * MemoryLayout<WCHAR>.stride)
        return ok && DWORD(truncatingIfNeeded: result[0]) == 0 && result[0] >> 32 == unnamedLength
    }

    fileprivate static func requireEmptyLock(_ file: HANDLE) throws {
        var info = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(file, &info), info.nNumberOfLinks == 1,
              info.nFileSizeHigh == 0, info.nFileSizeLow == 0,
              info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY) == 0,
              try onlyDefaultStream(file, directory: false) else {
            throw OldWindowsDataError.destinationInUse
        }
    }

    private func remove(_ file: URL, _ entry: Entry, alias: URL? = nil) throws {
        let flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
        let access = DWORD(DELETE) | DWORD(FILE_READ_ATTRIBUTES)
        guard WorkspaceRoot.ReadLease.accepts(file.path) else { throw OldWindowsDataError.destinationInUse }
        let native = "\\\\?\\" + PathRules.windows.native(file.path)
        let opened = native.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), flags, nil)
        }
        guard let opened, opened != INVALID_HANDLE_VALUE else { throw OldWindowsDataError.destinationInUse }
        defer { CloseHandle(opened) }
        // DELETE access without FILE_SHARE_DELETE pins the checked name until
        // disposition on this handle. Directories must be empty for it to work.
        var info = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(opened, &info), info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0,
              try Self.identity(file) == entry else { throw OldWindowsDataError.destinationInUse }
        if let alias {
            guard info.nNumberOfLinks > 1, try Self.identity(alias) == entry else { throw OldWindowsDataError.destinationInUse }
        } else {
            // Only the lock and empty directories lack another verified name.
            // Either may have received a named stream despite appearing empty.
            guard try Self.onlyDefaultStream(opened, directory: entry.kind == .directory) else {
                throw OldWindowsDataError.destinationInUse
            }
            if entry.kind == .regular {
                guard entry == lock, info.nFileSizeHigh == 0, info.nFileSizeLow == 0, info.nNumberOfLinks == 1 else {
                    throw OldWindowsDataError.destinationInUse
                }
            }
        }
        var deletion = FILE_DISPOSITION_INFO()
        deletion.DeleteFileA = 1
        guard SetFileInformationByHandle(opened, FileDispositionInfo, &deletion, DWORD(MemoryLayout.size(ofValue: deletion))) else {
            throw OldWindowsDataError.destinationInUse
        }
    }
}
