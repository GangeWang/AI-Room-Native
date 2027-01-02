#if os(Windows)
import Foundation
import WinSDK

/// Pin directory handles without FILE_SHARE_DELETE while using their paths.
/// Reject reparse points instead of silently following them into another tree,
/// and short names, which would let `GIT~1` pass for something other than `.git`.
public final class WorkspaceRoot {
    private let root: URL
    private let directories: [Handle]

    final class Handle {
        let value: HANDLE
        private var closed = false
        init(_ value: HANDLE) { self.value = value }

        func close() {
            guard !closed else { return }
            closed = true
            CloseHandle(value)
        }

        deinit { close() }
    }

    /// The folder itself may not be a link. A folder above it may, as when a
    /// developer's files were moved to another drive: the real place is used then.
    public init(_ folder: URL) throws {
        guard try Self.open(folder, directory: true) != nil else { throw WorkspaceFileError.missing(folder.path) }
        guard let landing = WindowsLandingPath.of(folder.path), let (top, names) = PathRules.windows.rooted(landing) else {
            throw WorkspaceFileError.unsafeFile(folder.path)
        }
        root = URL(fileURLWithPath: landing, isDirectory: true)
        directories = try (0...names.count).map { URL(fileURLWithPath: top + names.prefix($0).joined(separator: "/"), isDirectory: true) }.map {
            guard let directory = try Self.open($0, directory: true) else { throw WorkspaceFileError.missing($0.path) }
            return directory
        }
    }

    /// Pin the spelling a caller will reopen, not just the resolved destination.
    /// While held, a preview, digest and restore made through that path refer
    /// to the same file. Release before asking the owner for a decision.
    public final class ReadLease {
        private let handles: [Handle]

        /// Check before converting an external string to a file URL. Foundation
        /// may otherwise resolve a relative path or query a network share.
        public static func accepts(_ path: String) -> Bool {
            let rules = PathRules.windows
            guard let (drive, names) = rules.rooted(path) else { return false }
            return !rules.startsWithSeparator(drive) && !names.isEmpty && names.allSatisfy(rules.isPlainName)
        }

        public init(_ file: URL) throws {
            guard file.isFileURL, Self.accepts(file.path), let (drive, names) = PathRules.windows.rooted(file.path)
            else { throw WorkspaceFileError.unsafeFile(file.path) }

            var pins: [Handle] = []
            var folder = URL(fileURLWithPath: drive, isDirectory: true)
            for index in names.indices {
                if index > 0 { folder.appendPathComponent(names[index - 1], isDirectory: true) }
                guard let handle = try WorkspaceRoot.open(folder, directory: true) else {
                    throw WorkspaceFileError.missing(folder.path)
                }
                pins.append(handle)
            }
            let leaf = try WorkspaceRoot.required(file)
            // Backups reject reparse data even when the tag is not a link.
            var info = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(leaf.value, &info) else { throw failure(GetLastError()) }
            guard info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0 else {
                throw WorkspaceFileError.unsafeFile(file.path)
            }
            pins.append(leaf)
            handles = pins
        }
    }

    private static func failure(_ code: DWORD) -> NSError { WindowsFileCalls.failure(code) }

    static func native(_ url: URL) throws -> String {
        guard let native = try WindowsLandingPath.extended(url) else { throw WorkspaceFileError.unsafeFile(url.path) }
        return native
    }

    static func open(_ url: URL, directory: Bool = false, removing: Bool = false, restoringDate: Bool = false) throws -> Handle? {
        return try native(url).withCString(encodedAs: UTF16.self) { name in
            let flags = DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS)
            // FILE_READ_ATTRIBUTES alone does not participate in rename exclusion.
            let access: DWORD, share: DWORD
            if removing {
                access = DWORD(GENERIC_READ) | DWORD(DELETE)
                share = 0
            } else {
                access = directory ? DWORD(FILE_LIST_DIRECTORY) | DWORD(FILE_READ_ATTRIBUTES)
                    : DWORD(GENERIC_READ) | (restoringDate ? DWORD(FILE_WRITE_ATTRIBUTES) : 0)
                share = directory ? DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE) : DWORD(FILE_SHARE_READ)
            }
            let raw = CreateFileW(name, access, share, nil, DWORD(OPEN_EXISTING), flags, nil)
            guard raw != INVALID_HANDLE_VALUE, let raw else {
                let code = GetLastError()
                if code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND { return nil }
                throw failure(code)
            }
            let handle = Handle(raw)
            var value = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(handle.value, &value) else { throw failure(GetLastError()) }
            let attributes = value.dwFileAttributes
            guard attributes & DWORD(FILE_ATTRIBUTE_DEVICE) == 0, try !WindowsFileCalls.isLink(handle.value, attributes: attributes),
                  (attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0) == directory,
                  GetFileType(handle.value) == FILE_TYPE_DISK else { throw WorkspaceFileError.unsafeFile(url.path) }
            if removing && attributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0 { throw failure(DWORD(ERROR_ACCESS_DENIED)) }
            return handle
        }
    }

    static func required(_ file: URL) throws -> Handle {
        guard let handle = try open(file) else { throw WorkspaceFileError.missing(file.path) }
        return handle
    }

    private func withParent<T>(_ path: String, create: Bool, _ action: (URL) throws -> T) throws -> T? {
        try withPinnedParent(path, create: create) { file, _ in try action(file) }
    }

    private func withPinnedParent<T>(_ path: String, create: Bool, _ action: (URL, [Handle]) throws -> T) throws -> T? {
        let parts = try Self.pathComponents(path)
        var parent = root
        var pins = directories
        for part in parts.dropLast() {
            guard WindowsLandingPath.isOwnName(part, in: parent) else { throw WorkspaceFileError.unsafeFile(path) }
            parent.appendPathComponent(part, isDirectory: true)
            if let handle = try Self.open(parent, directory: true) { pins.append(handle); continue }
            guard create else { return nil }
            try Self.native(parent).withCString(encodedAs: UTF16.self) { name in
                guard CreateDirectoryW(name, nil) else { throw Self.failure(GetLastError()) }
            }
            guard let handle = try Self.open(parent, directory: true) else { throw WorkspaceFileError.missing(path) }
            pins.append(handle)
        }
        return try withExtendedLifetime(pins) {
            guard WindowsLandingPath.isOwnName(parts[parts.count - 1], in: parent) else { throw WorkspaceFileError.unsafeFile(path) }
            return try action(parent.appendingPathComponent(parts[parts.count - 1], isDirectory: false), pins)
        }
    }

    private static func chunk(_ source: Handle, _ size: Int = 65_536) throws -> Data {
        var bytes = Data(count: size)
        var n: DWORD = 0
        try bytes.withUnsafeMutableBytes { buffer in
            guard ReadFile(source.value, buffer.baseAddress, DWORD(size), &n, nil) else { throw failure(GetLastError()) }
        }
        bytes.count = Int(n)
        return bytes
    }

    static func same(_ a: Handle, _ b: Handle) throws -> Bool {
        while true {
            let left = try chunk(a)
            guard try chunk(b) == left else { return false }
            if left.isEmpty { return true }
        }
    }

    public static func equal(_ a: URL, _ b: URL, checkPermissions: Bool = false) throws -> Bool {
        try same(required(a), required(b))
    }

    /// Read through a single, non-link handle. Windows does not restore POSIX modes.
    static func readSnapshot(_ url: URL, receive: (Data) -> Void) throws -> Int? {
        let file = try required(url)
        while true {
            let part = try chunk(file)
            if part.isEmpty { return nil }
            receive(part)
        }
    }

    /// Feed only the additional data restored by a Windows snapshot to the
    /// transaction's integrity check. A present empty mark must contribute too.
    @discardableResult
    public static func readUndoDetails(_ url: URL, receive: (Data) -> Void) throws -> Bool {
        try inspectUndoDetails(url, receive: receive).marked
    }

    /// Report what was hashed from the same handle. Removing the mark does
    /// not remove the owner's hidden, pinned or indexing attributes.
    public static func inspectUndoDetails(_ url: URL, receive: (Data) -> Void) throws
        -> (marked: Bool, hasAttributes: Bool) {
        let result = try readUndoMetadata(url, receive: receive)
        return (result.marked, result.attributes != .none)
    }

    /// A new download can inherit Hidden, but never pinning or indexing flags.
    public enum UndoAttributes { case none, hiddenOnly, ownerManaged }

    public static func readUndoMetadata(_ url: URL, receive: (Data) -> Void) throws
        -> (marked: Bool, attributes: UndoAttributes) {
        let file = try required(url)
        let flags = try WindowsRemoval.Revision(file.value).attributes & WindowsUndoMetadata.preserved
        let download = try WindowsDownload.read(url, file: file.value)
        receive(Data("\(flags):\(download != nil):".utf8))
        try download?.consume(receive)
        let attributes: UndoAttributes
        switch flags {
        case 0: attributes = .none
        case DWORD(FILE_ATTRIBUTE_HIDDEN): attributes = .hiddenOnly
        default: attributes = .ownerManaged
        }
        return (download != nil, attributes)
    }

    public static func readRegularFile(_ url: URL) throws -> (data: Data, identity: WorkspaceIdentity) {
        try readContents(required(url))
    }

    private static func readContents(_ h: Handle) throws -> (data: Data, identity: WorkspaceIdentity) {
        var info = FILE_ID_INFO()
        guard GetFileInformationByHandleEx(h.value, FileIdInfo, &info, DWORD(MemoryLayout<FILE_ID_INFO>.size)) else {
            throw failure(GetLastError())
        }
        let identity = WorkspaceIdentity(volume: info.VolumeSerialNumber, identifier: withUnsafeBytes(of: info.FileId) { Data($0) })
        var data = Data()
        while true {
            let part = try chunk(h)
            if part.isEmpty { return (data, identity) }
            data.append(part)
        }
    }

    public func read(_ path: String, offset: Int, count: Int) throws -> Data {
        guard offset >= 0, count >= 0 else { throw WorkspaceFileError.unsafeFile(path) }
        let result = try withParent(path, create: false) { file -> Data in
            let handle = try Self.required(file)
            var position = LARGE_INTEGER()
            position.QuadPart = Int64(offset)
            guard SetFilePointerEx(handle.value, position, nil, DWORD(FILE_BEGIN)) else { throw Self.failure(GetLastError()) }
            var bytes = Data()
            while bytes.count < count {
                let part = try Self.chunk(handle, min(count - bytes.count, 65_536))
                if part.isEmpty { break }
                bytes.append(part)
            }
            return bytes
        }
        guard let result else { throw WorkspaceFileError.missing(path) }
        return result
    }

    public func forEachName(in path: String, _ visit: (String) -> Void) throws {
        func list(_ url: URL) throws {
            guard let handle = try Self.open(url, directory: true) else { throw WorkspaceFileError.missing(path) }
            try withExtendedLifetime(handle) {
                for name in try FileManager.default.contentsOfDirectory(atPath: url.path) { visit(name) }
            }
        }
        if path.isEmpty { try list(root) }
        else if try withParent(path, create: false, list) == nil { throw WorkspaceFileError.missing(path) }
    }

    private static func write(_ data: Data, to file: Handle) throws {
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                var written: DWORD = 0
                guard WriteFile(file.value, base.advanced(by: offset), DWORD(min(bytes.count - offset, 65_536)),
                                &written, nil), written != 0 else { throw failure(GetLastError()) }
                offset += Int(written)
            }
        }
    }

    private static func create(_ url: URL, _ body: (Handle) throws -> Void) throws {
        try native(url).withCString(encodedAs: UTF16.self) { name in
            let access = DWORD(GENERIC_WRITE) | DWORD(FILE_READ_ATTRIBUTES)
            let raw = CreateFileW(name, access, 0, nil, DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            guard raw != INVALID_HANDLE_VALUE, let raw else {
                let code = GetLastError()
                if code == ERROR_ALREADY_EXISTS || code == ERROR_FILE_EXISTS {
                    throw WorkspaceFileError.recoveryRequired(url.path)
                }
                throw failure(code)
            }
            do { try body(Handle(raw)) }
            catch {
                _ = DeleteFileW(name)
                throw error
            }
        }
    }

    /// Read only a small, ordinary preference file under the pinned directory.
    /// A hard link, custom ACL or another stream makes it somebody else's file.
    public func preference(_ path: String) throws -> (data: Data, identity: WorkspaceIdentity)? {
        guard Self.isPreferenceName(path) else { throw WorkspaceFileError.unsafeFile(path) }
        return try withParent(path, create: false) { file -> (data: Data, identity: WorkspaceIdentity)? in
            guard let handle = try Self.open(file) else { return nil }
            return try Self.preference(handle, at: path)
        } ?? nil
    }

    private static func isPreferenceName(_ path: String) -> Bool {
        path.hasPrefix(".airoom-") && path.hasSuffix(".json") && PathRules.windows.isPlainName(path)
    }

    private static func preference(_ file: Handle, at path: String) throws -> (data: Data, identity: WorkspaceIdentity) {
        var size = LARGE_INTEGER()
        guard GetFileSizeEx(file.value, &size), (1...4096).contains(size.QuadPart) else {
            throw WorkspaceFileError.unsafeFile(path)
        }
        try WindowsUndoMetadata.requireRestorable(file.value, at: path)
        return try readContents(file)
    }

    /// A preference is the one case where the previous, verified record can be
    /// retired after publication. Neither this nor a failed rollback unlinks by name.
    public func savePreference(_ bytes: Data, at path: String, replacing old: (data: Data, identity: WorkspaceIdentity)?) throws {
        guard Self.isPreferenceName(path), (1...4096).contains(bytes.count) else { throw WorkspaceFileError.unsafeFile(path) }
        let retained = old.map { ($0.data, $0.identity, ".previous-\(UUID())") }
        try publish(bytes, at: path, preserving: retained, preference: true)
    }

    /// Publish a new file without ever replacing another entry. When a recovery
    /// copy is requested, keep the inspected original (including its identity,
    /// permissions and streams), never a file that later acquired its name.
    public func publishNew(_ bytes: Data, at path: String,
                           preserving original: (data: Data, identity: WorkspaceIdentity, name: String)? = nil) throws {
        try publish(bytes, at: path, preserving: original, preference: false)
    }

    private func publish(_ bytes: Data, at path: String,
                         preserving original: (data: Data, identity: WorkspaceIdentity, name: String)?, preference: Bool) throws {
        let done = try withParent(path, create: false) { target in
            let folder = target.deletingLastPathComponent()
            let temporary = folder.appendingPathComponent(".prepared-\(UUID())", isDirectory: false)
            let raw = try Self.native(temporary).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE) | DWORD(DELETE), 0, nil,
                            DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
            guard let raw, raw != INVALID_HANDLE_VALUE else { throw Self.failure(GetLastError()) }
            let pending = Handle(raw)
            do {
                try Self.write(bytes, to: pending)
                guard FlushFileBuffers(raw) else { throw Self.failure(GetLastError()) }
                if let original {
                    guard PathRules.windows.isPlainName(original.name),
                          let previous = try Self.open(target, removing: true) else {
                        throw WorkspaceFileError.conflict([path])
                    }
                    let inspected = try preference ? Self.preference(previous, at: path) : Self.readContents(previous)
                    guard inspected.identity == original.identity, inspected.data == original.data else {
                        throw WorkspaceFileError.conflict([path])
                    }
                    let retained = folder.appendingPathComponent(original.name, isDirectory: false)
                    try WindowsRemoval.move(previous.value, to: retained)
                    do { try WindowsRemoval.move(pending.value, to: target) }
                    catch {
                        do { try WindowsRemoval.move(previous.value, to: target) }
                        catch { throw WorkspaceFileError.recoveryRequired(retained.path) }
                        throw error
                    }
                    if preference { try? WindowsRemoval.remove(previous.value) }
                } else {
                    try WindowsRemoval.move(pending.value, to: target)
                }
            } catch {
                // Only the new handle is ours, never a file found by path.
                try? WindowsRemoval.remove(pending.value)
                throw error
            }
            return true
        }
        guard done == true else { throw WorkspaceFileError.missing(path) }
    }

    public static func writeJournal(_ data: Data, to journal: URL) throws {
        try create(journal) { destination in
            try write(data, to: destination)
            guard FlushFileBuffers(destination.value) else { throw failure(GetLastError()) }
        }
    }

    /// A task may supply a mark for a new file, never the owner's cloud
    /// or indexing flags. Undo can combine original bytes with later details.
    private enum CopyDetails {
        case dates
        case addition(URL)
        case owner(URL, latest: Handle? = nil)
    }

    private static func copy(_ source: Handle, to destination: URL, preserving metadata: CopyDetails?,
                             created: (Handle) throws -> Void = { _ in }) throws {
        try create(destination) { file in
            try created(file)
            while true {
                let bytes = try chunk(source)
                if bytes.isEmpty { break }
                try write(bytes, to: file)
            }
            guard let metadata else { return }
            let original: URL?, details: Handle?, ownerFlags: Bool
            switch metadata {
            case .dates: (original, details, ownerFlags) = (nil, nil, false)
            case .addition(let url): (original, details, ownerFlags) = (url, nil, false)
            case .owner(let url, let latest): (original, details, ownerFlags) = (url, latest, true)
            }
            if let original, let mark = try WindowsDownload.read(original, file: (details ?? source).value) {
                try mark.copy(to: destination, file: file.value)
            }
            try WindowsUndoMetadata.transfer(from: source.value, to: file.value,
                                             includeOwnerFlags: ownerFlags, attributesFrom: details?.value)
        }
    }

    public func saveOriginal(_ path: String, expected: URL, to saved: URL, checkPermissions: Bool,
                             removing: Bool = false, forward: Bool = true) throws {
        let captured = try withParent(path, create: false) { url in
            guard let actual = try Self.open(url), try Self.same(actual, Self.required(expected)) else {
                throw WorkspaceFileError.conflict([path])
            }
            guard SetFilePointerEx(actual.value, LARGE_INTEGER(), nil, DWORD(FILE_BEGIN)) else {
                throw Self.failure(GetLastError())
            }
            if removing { try WindowsUndoMetadata.requireRestorable(actual.value, at: url.path, savingDownload: forward) }
            try Self.copy(actual, to: saved, preserving: forward ? .owner(url) : .dates)
            if removing {
                let backup = try Self.required(saved)
                try WindowsUndoMetadata.verify(actual.value, at: url, against: backup.value, at: saved)
            }
            return true
        }
        guard captured == true else { throw WorkspaceFileError.conflict([path]) }
    }

    public func saveReplacement(_ replacement: URL, to saved: URL, expected: URL?, before: URL?,
                                restoringFrom original: URL? = nil) throws {
        // Only an addition takes a download mark from the worktree. An
        // existing file keeps its own streams through ReplaceFileW.
        if let original {
            try Self.saveUndoVersion(replacement, details: original, to: saved)
        } else {
            try Self.copy(Self.required(replacement), to: saved, preserving: before == nil ? .addition(replacement) : .dates)
        }
    }

    /// A second Apply can delete an earlier edit. Undo needs the first
    /// content, but the owner's mark and file attributes at deletion time.
    public static func saveUndoVersion(_ first: URL, details: URL, to destination: URL) throws {
        try copy(required(first), to: destination, preserving: .owner(details, latest: required(details)))
    }

    private static func matches(_ file: URL, _ expected: URL?) throws -> Bool {
        let actual = try open(file)
        guard let expected else { return actual == nil }
        let saved = try required(expected)
        guard let actual else { return false }
        return try same(saved, actual)
    }

    public func matches(_ path: String, _ expected: URL?, checkPermissions: Bool) throws -> Bool {
        try withParent(path, create: false) { try Self.matches($0, expected) } ?? (expected == nil)
    }

    /// An inspection grants no permission to write. The owner can only agree
    /// to keep these entries. Every actual removal is checked independently.
    public func protection(_ path: String, before expected: URL, savingDownload: Bool = true,
                           matchesAddition: ((URL) -> Bool)? = nil) throws -> WindowsOriginalKept? {
        try withParent(path, create: false) { file -> WindowsOriginalKept? in
            guard let current = try Self.open(file), try Self.same(current, Self.required(expected)) else {
                throw WorkspaceFileError.conflict([path])
            }
            do {
                let marked = try WindowsUndoMetadata.requireRestorable(current.value, at: file.path, savingDownload: savingDownload)
                if marked {
                    // A different program can hold the named stream open
                    // independently. Its presence alone is not a readable backup.
                    guard (try? WindowsDownload.read(file, file: current.value)) != nil else {
                        return WindowsOriginalKept(path: file.path, reason: .inspection)
                    }
                }
                if let matchesAddition, !matchesAddition(file) {
                    let attributes = try WindowsRemoval.Revision(current.value).attributes & WindowsUndoMetadata.preserved
                    if attributes != 0 { return WindowsOriginalKept(path: file.path, reason: .attributes) }
                    return WindowsOriginalKept(path: file.path, reason: marked ? .streams : .inspection)
                }
                return nil
            } catch let reason as WindowsOriginalKept { return reason }
        } ?? nil
    }

    /// An opaque identity for a short-lived confirmation. Keep the volume,
    /// both halves of the ID and the change time, even for equal contents.
    public func reviewVersion(_ path: String) throws -> Data? {
        try withParent(path, create: false) { file -> Data? in
            guard let handle = try Self.open(file) else { return nil }
            let id = try WindowsFileID(handle: handle.value), info = try WindowsRemoval.Revision(handle.value)
            return Data("\(id.volume):\(id.high):\(id.low):\(info.changed):\(info.attributes)".utf8)
        } ?? nil
    }

    private static func install(_ prepared: URL, as file: URL, _ path: String) throws {
        try native(prepared).withCString(encodedAs: UTF16.self) { from in
            try native(file).withCString(encodedAs: UTF16.self) { to in
                guard MoveFileExW(from, to, 0) else {
                    let code = GetLastError()
                    if code == ERROR_ALREADY_EXISTS || code == ERROR_FILE_EXISTS { throw WorkspaceFileError.conflict([path]) }
                    throw failure(code)
                }
            }
        }
    }

    /// A deleted file has more than its default stream: access rules, alternate
    /// streams, attributes and timestamps. Keep the NTFS entry itself until the
    /// whole write has succeeded. Closing a handle alone never requests deletion.
    public final class PendingRemovals {
        private struct Held {
            let file, expected: Handle
            let original, retained, snapshot: URL
            let revision: WindowsRemoval.Revision
            let originalAccess: WindowsUndoMetadata.Access?
            let pins: [Handle]
            let record: OriginalRetention.Item?
        }

        private let owner: WorkspaceRoot
        private let journal: URL
        private let ledger: OriginalRetention?
        private var staging: WorkspaceRoot?
        private var held: [Held] = []

        public init(in owner: WorkspaceRoot, beside journal: URL, preparation: WorkspacePreparation? = nil) {
            self.owner = owner
            self.journal = journal
            ledger = preparation?.originals
        }

        public func hold(_ path: String, expected: URL, verifyingSnapshot: Bool = false) throws {
            // A durable snapshot and its retained original travel together to
            // recovery. The older in-process transaction has no private snapshot.
            let parent = verifyingSnapshot ? expected.deletingLastPathComponent() : journal.deletingLastPathComponent()
            let storage = try staging ?? WorkspaceRoot(parent)
            staging = storage
            let item = try owner.withPinnedParent(path, create: false) { original, pins -> Held in
                let snapshot = try WorkspaceRoot.required(expected)
                guard let file = try WorkspaceRoot.open(original, removing: true),
                      try WorkspaceRoot.same(file, snapshot) else { throw WorkspaceFileError.conflict([path]) }
                let access = verifyingSnapshot ? try WindowsUndoMetadata.Access(file.value) : nil
                if verifyingSnapshot {
                    try WindowsUndoMetadata.verify(file.value, at: original, against: snapshot.value, at: expected)
                }
                let record = try ledger?.begin(WindowsOriginals.proof(file.value, at: original, digest: ledger?.digest),
                                               path: path, snapshot: expected)
                let name = record?.receipt.name ?? ".airoom-retained-\(UUID())"
                let location = record?.receipt.besideTarget == true ? original.deletingLastPathComponent() : storage.root
                var retained = location.appendingPathComponent(name, isDirectory: false)
                do { try WindowsRemoval.move(file.value, to: retained) }
                catch let error as NSError where record == nil && error.domain == "Win32" && error.code == Int(ERROR_NOT_SAME_DEVICE) {
                    // Keep the exact same entry on its own volume. The worktree
                    // already ignores private .airoom-UUID temporary files.
                    // Never identify a retained original by its name alone.
                    retained = original.deletingLastPathComponent().appendingPathComponent(".airoom-\(UUID())", isDirectory: false)
                    try WindowsRemoval.move(file.value, to: retained)
                } catch {
                    if let record { try ledger?.finish(record) }
                    throw error
                }
                let revision: WindowsRemoval.Revision
                do { revision = try WindowsRemoval.Revision(file.value) }
                catch {
                    do { try WindowsRemoval.move(file.value, to: original) }
                    catch { throw WorkspaceFileError.recoveryRequired(retained.path) }
                    if let record { try ledger?.finish(record) }
                    throw error
                }
                return Held(file: file, expected: snapshot, original: original, retained: retained, snapshot: expected, revision: revision,
                            originalAccess: access, pins: pins, record: record)
            }
            guard let item else { throw WorkspaceFileError.conflict([path]) }
            held.append(item)
        }

        public func commit() throws { try finish(removing: true) }
        public func rollback() throws { try finish(removing: false) }

        private func finish(removing: Bool) throws {
            var unresolved: [String] = []
            for item in held.reversed() {
                defer { item.file.close(); item.expected.close() }
                do {
                    for handle in [item.file, item.expected] {
                        guard SetFilePointerEx(handle.value, LARGE_INTEGER(), nil, DWORD(FILE_BEGIN)) else {
                            throw WindowsFileCalls.failure()
                        }
                    }
                    guard try WorkspaceRoot.same(item.file, item.expected),
                          try WindowsRemoval.Revision(item.file.value) == item.revision else {
                        throw WorkspaceFileError.conflict([item.original.path])
                    }
                    if let record = item.record {
                        try ledger?.requireActive(record)
                        guard try WindowsOriginals.proof(item.file.value, at: item.retained, digest: ledger?.digest) == record.receipt.original else {
                            throw WorkspaceFileError.recoveryRequired(item.retained.path)
                        }
                    }
                    if removing {
                        if let access = item.originalAccess {
                            try WindowsUndoMetadata.verify(item.file.value, at: item.retained,
                                                           against: item.expected.value, at: item.snapshot, originalAccess: access)
                        }
                        try WindowsRemoval.remove(item.file.value)
                    } else {
                        try WindowsRemoval.move(item.file.value, to: item.original)
                    }
                    if let record = item.record { try ledger?.finish(record) }
                } catch {
                    // A newer file at the old name stays there. Give the owner
                    // the exact place of every original that could not go back.
                    unresolved.append(item.retained.path)
                }
            }
            held.removeAll()
            staging = nil
            if !unresolved.isEmpty { throw WorkspaceFileError.recoveryRequired(unresolved.joined(separator: "\n")) }
        }
    }

    /// A rollback can remove a file added before the interruption. Its main
    /// stream can still match while another writer has added data of its own.
    private static func removalCandidate(_ file: URL, path: String, expected: URL?, frozen: Bool) throws -> Handle {
        guard let handle = try open(file, removing: true) else { throw WorkspaceFileError.conflict([path]) }
        if let expected {
            let snapshot = try required(expected)
            guard try same(handle, snapshot) else { throw WorkspaceFileError.conflict([path]) }
            // Undo itself can be interrupted after reinstalling an original.
            // Only the exact details already present in its frozen copy are ours.
            if frozen, try WindowsUndoMetadata.includesDownload(snapshot.value, at: expected) {
                try WindowsUndoMetadata.verify(handle.value, at: file, against: snapshot.value, at: expected)
                return handle
            }
        }
        try WindowsUndoMetadata.requireRestorable(handle.value, at: file.path)
        return handle
    }

    /// Check the whole recovery plan before applying its first reverse edit.
    public func checkRecoveryRemoval(_ path: String, frozen: URL? = nil) throws {
        let checked = try withParent(path, create: false) {
            try Self.removalCandidate($0, path: path, expected: frozen, frozen: frozen != nil)
        }
        if checked == nil { throw WorkspaceFileError.conflict([path]) }
    }

    /// Reopen only the recorded entries with their real target parents pinned.
    public func settleOriginals(_ preparation: WorkspacePreparation, restoring: Bool, checking: Bool = false) throws -> Set<String> {
        let ledger = preparation.originals
        var restored = Set<String>()
        let pending = try ledger.pending()
        guard !pending.isEmpty else { return restored }
        let storage = try WorkspaceRoot(ledger.directory)
        try withExtendedLifetime(storage) {
            for item in pending {
                guard let moved = try withParent(item.path, create: false, { target in
                    try WindowsOriginals.settle(item, target: target, ledger: ledger, restoring: restoring, checking: checking)
                }) else { throw WorkspaceFileError.recoveryRequired(item.location(for: root.appendingPathComponent(item.path)).path) }
                if moved { restored.insert(item.path) }
            }
        }
        return restored
    }

    /// Keep the target directory pinned and remove only the exact regular
    /// file recorded on creation. Additional streams, access rules and links
    /// require the same protection as an original during recovery.
    public func recoverPreparation(_ preparation: WorkspacePreparation) throws {
        guard let (item, path, source) = try preparation.pending() else { return }
        _ = try withParent(path, create: false) { file in
            let url = file.deletingLastPathComponent().appendingPathComponent(item.name)
            if item.isReservation {
                guard let handle = try Self.open(url) else { return }
                var info = BY_HANDLE_FILE_INFORMATION()
                guard GetFileInformationByHandle(handle.value, &info),
                      info.nNumberOfLinks == 1, info.nFileSizeHigh == 0, info.nFileSizeLow == 0 else {
                    throw WorkspaceFileError.conflict([url.path])
                }
                // An empty default stream does not rule out other content.
                try WindowsUndoMetadata.requireRestorable(handle.value, at: url.path)
                try preparation.preserve(item)
                return
            }
            guard let handle = try Self.open(url, removing: true) else { return }
            let id = try WindowsFileID(handle: handle.value)
            guard item.matches(id.entry(kind: .regular, fileSystem: nil, legacyIndex: nil)) else {
                throw WorkspaceFileError.conflict([url.path])
            }
            let saved = try Self.required(source)
            let marked = try WindowsUndoMetadata.requireRestorable(handle.value, at: url.path, savingDownload: true)
            if marked {
                guard try WindowsDownload.equal(url, handle.value, source, saved.value, marked: true) else {
                    throw WorkspaceFileError.conflict([url.path])
                }
            }
            while true {
                let part = try Self.chunk(handle)
                if part.isEmpty { break }
                guard try Self.chunk(saved, part.count) == part else { throw WorkspaceFileError.conflict([url.path]) }
            }
            try WindowsRemoval.remove(handle.value)
        }
        try preparation.finish(item.token)
    }

    public func replace(_ path: String, expected: URL?, with replacement: URL?, checkPermissions: Bool) throws {
        try replace(path, expected: expected, with: replacement, checkPermissions: checkPermissions, preparation: nil)
    }

    public func replace(_ path: String, expected: URL?, with replacement: URL?, checkPermissions: Bool,
                        preparation: WorkspacePreparation?) throws {
        let found = try withParent(path, create: replacement != nil) { file in
            if let replacement {
                // A new file must inherit the destination's ACL. Do not
                // move it into place from a different private directory.
                let token = Foundation.UUID()
                let temporary = file.deletingLastPathComponent().appendingPathComponent(".airoom-\(token)")
                let restoring = expected == nil && checkPermissions
                try preparation?.reserve(token, path: path, source: replacement)
                var registered = false
                var prepared = false
                do {
                    try Self.copy(Self.required(replacement), to: temporary, preserving: restoring ? .owner(replacement) : nil) { temp in
                        guard let preparation else { return }
                        let id = try WindowsFileID(handle: temp.value)
                        try preparation.record(token, file: id.entry(kind: .regular, fileSystem: nil, legacyIndex: nil))
                        registered = true
                        try preparation.created(path)
                    }
                    prepared = true
                    guard try Self.matches(file, expected) else { throw WorkspaceFileError.conflict([path]) }
                    if let expected {
                        try WindowsOriginals.exchange(file, for: temporary, expected: expected, replacement: replacement,
                                                      path: path, preparation: preparation)
                    } else { try Self.install(temporary, as: file, path) }
                } catch {
                    if let preparation {
                        if registered { try recoverPreparation(preparation) }
                        else { try preparation.finish(token) }
                    } else if prepared { try? TransactionFiles().unlinkIfPresent(temporary) }
                    throw error
                }
                try preparation?.finish(token)
            } else if let expected {
                // Check again on the same exclusive handle that removes the
                // addition. In-process rollback also passes through here.
                let candidate = try Self.removalCandidate(file, path: path, expected: expected, frozen: checkPermissions)
                try WindowsRemoval.remove(candidate.value)
            } else if try Self.open(file) != nil {
                throw WorkspaceFileError.conflict([path])
            }
            return true
        }
        if found == nil, expected != nil { throw WorkspaceFileError.conflict([path]) }
    }
}
#endif
