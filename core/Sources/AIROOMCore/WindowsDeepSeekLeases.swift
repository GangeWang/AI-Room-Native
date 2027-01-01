#if os(Windows)
import AIROOMFiles
import Foundation

/// Finishes the removal of DeepSeek copies that an interrupted AI Room could
/// not finish itself. Whoever makes a copy holds the lease beside it from before
/// the folder exists until after it is gone. A lease that can be taken and a
/// folder with the recorded identity therefore mean that nobody needs it.
/// Anything less certain stays as it is, and no failure here stops a request.
package struct WindowsDeepSeekLeases {
    fileprivate typealias Rules = DeepSeekCopyLease<WindowsRecycleFiles.Stamp>

    package struct Leftover: Equatable, Sendable {
        package let location: URL
        package let issue: DeepSeekCopyIssue
    }

    fileprivate let temporary: URL
    fileprivate let files: any DeepSeekLeaseIO
    private let clock: () -> Date
    private let pause: () -> Void
    private static let refusals = Refusals()

    package init(temporary: URL) { self.init(temporary: temporary, files: NativeDeepSeekLeaseIO(), clock: Date.init) }

    init(temporary: URL, files: any DeepSeekLeaseIO, clock: @escaping () -> Date,
         pause: @escaping () -> Void = { Thread.sleep(forTimeInterval: 0.01) }) {
        self.temporary = temporary
        self.files = files
        self.clock = clock
        self.pause = pause
    }

    fileprivate func slot(_ copy: String) -> URL { temporary.appendingPathComponent(copy, isDirectory: true) }
    fileprivate func aside(_ copy: String) -> URL { temporary.appendingPathComponent(DeepSeekCopyNames.aside(copy), isDirectory: true) }
    private func record(_ copy: String) -> URL { temporary.appendingPathComponent(DeepSeekCopyNames.lease(copy), isDirectory: false) }

    /// No folder on the way to the copies can be renamed or replaced meanwhile.
    fileprivate func pinned<T>(_ body: () throws -> T) throws -> T {
        try files.withDirectory(temporary, under: temporary) { _ in try body() }
    }

    private func issue(_ error: any Error) -> DeepSeekCopyIssue {
        if error is WindowsFolderTooDeep { return .tooDeep }
        return switch WindowsRecycleFiles.failure(error) {
        case .busy: .busy
        case .denied: .denied
        default: .unavailable
        }
    }

    fileprivate func place(_ url: URL) -> Rules.Place {
        do {
            guard let entry = try files.entry(at: url) else { return .vacant }
            return entry.kind == .directory ? .folder(try files.identity(of: url)) : .other
        } catch where WindowsRecycleFiles.failure(error) == .missing {
            return .vacant // Gone between the two looks.
        } catch { return .unreadable(issue(error)) }
    }

    // MARK: For one request

    /// The lease of a free slot, or nil. A left-over in the slot is removed
    /// first when `removals` still allows one. Somebody who `insists` has only
    /// this slot and does not wait out an earlier refusal. The request still has
    /// to read `source`, so a copy that has anything to do with it stays.
    func claim(_ copy: String, for source: URL, removals: inout Int, insists: Bool) -> Claim? {
        guard !concerns(copy, source) else { return nil }
        return try? pinned { () throws -> Claim? in
            // A lease exists before its folder, so look at the folders first.
            // Nothing is written beside a folder that never had one.
            if try files.entry(at: slot(copy)) != nil || files.entry(at: aside(copy)) != nil,
               try files.entry(at: record(copy)) == nil { return nil }
            guard let lease = take(copy, insists: insists),
                  settle(copy, lease, removals: &removals, insists: insists) else { return nil }
            return Claim(self, copy, lease)
        }
    }

    /// Whether the source is one of the two folders of this copy, in one or around
    /// one, by any name. One that cannot be followed counts.
    private func concerns(_ copy: String, _ source: URL) -> Bool {
        let copies = WorkspaceCopies()
        return copies.overlaps(source, slot(copy)) || copies.overlaps(source, aside(copy))
    }

    /// The settings page holds a lease for an instant when it asks whether it
    /// is taken. That must not cost a session, which has no other slot.
    private func take(_ copy: String, insists: Bool) -> WindowsFileLease? {
        for attempt in 0..<(insists ? 5 : 1) {
            if attempt > 0 { pause() }
            do { return try files.lease(record(copy)) }
            catch where WindowsRecycleFiles.failure(error) == .busy { continue }
            catch { return nil }
        }
        return nil
    }

    /// Removes the first other left-over that has not just been refused. The
    /// number of leases, not the size of the temporary folder, bounds the work.
    func sweep(sparing source: URL) {
        let names = (try? files.names(in: temporary, startingWith: DeepSeekCopyNames.leasePrefix)) ?? []
        var removals = 1
        for copy in names.compactMap(DeepSeekCopyNames.copy(ofLease:)).sorted() {
            if removals == 0 { return }
            if Self.refusals.isRecent(record(copy), at: clock()) || concerns(copy, source) { continue }
            try? pinned {
                guard let lease = take(copy, insists: false),
                      settle(copy, lease, removals: &removals, insists: false) else { return }
                try lease.remove()
            }
        }
    }

    /// Whether slot and private name are free now. Every step can be interrupted
    /// and is decided again from the disk, so the next holder just goes on.
    private func settle(_ copy: String, _ lease: WindowsFileLease, removals: inout Int, insists: Bool) -> Bool {
        let slot = slot(copy), aside = aside(copy)
        var working = false, isReleased = false
        func mayWork() -> Bool {
            if working { return true }
            guard removals > 0, insists || !Self.refusals.isRecent(record(copy), at: clock()) else { return false }
            removals -= 1
            working = true
            return true
        }
        /// NTFS renames a folder only while nobody has anything in it open, however
        /// little. Its own name will do. A refused rename always reports missing
        /// rights, so look for the cause while everything is still in its place.
        func release(_ folder: URL, _ own: WindowsRecycleFiles.Stamp) throws {
            try files.checkReaders(folder)
            do { try files.move(folder, to: aside, matching: own) }
            catch where WindowsRecycleFiles.failure(error) == .denied {
                // The rights have just been checked. Some open handles share everything.
                throw WindowsRecycleFiles.Failure.busy
            }
            isReleased = true
        }
        do {
            // Moving, erasing and seeing that it is gone.
            for _ in 0..<3 {
                let known = Rules.decode(try lease.read(limit: Rules.limit), name: copy)
                switch Rules.next(known, slot: place(slot), aside: place(aside)) {
                case .free:
                    Self.refusals.forget(record(copy))
                    return true
                case .moveAside(let own):
                    guard mayWork() else { return false }
                    try release(slot, own)
                case .erase(let own):
                    guard mayWork() else { return false }
                    // After an interruption somebody may have opened it there.
                    if !isReleased { try release(aside, own) }
                    try files.eraseUnread(aside, matching: own)
                case .keep:
                    // A lease that never got a folder says nothing about this one.
                    if known == .unused { try? lease.remove() }
                    return false
                }
            }
        } catch {
            if working { Self.refusals.note(issue(error), record(copy), at: clock()) }
        }
        return false
    }

    /// The lease of one copy, for as long as the copy may be used.
    final class Claim {
        private let leases: WindowsDeepSeekLeases
        private let copy: String
        private var lease: WindowsFileLease?
        private var own: WindowsRecycleFiles.Stamp?

        fileprivate init(_ leases: WindowsDeepSeekLeases, _ copy: String, _ lease: WindowsFileLease) {
            self.leases = leases
            self.copy = copy
            self.lease = lease
        }

        deinit { end() }

        /// Makes the folder under its private name and records it before it gets
        /// the public one, so there is no moment at which it could be anybody's.
        /// The one that was made is held until the caller has its identity. Before
        /// that any end, also of the process, takes the folder along. After a
        /// failure the lease has ended and the caller goes on without it.
        func place() -> TransactionFiles.Entry? {
            guard let lease else { return nil }
            let files = leases.files, slot = leases.slot(copy)
            let placed = try? leases.pinned {
                let folder = try files.makeDirectory(leases.aside(copy))
                defer { folder.close() }
                try lease.write(Rules.encode(folder.stamp, name: copy))
                try files.place(folder, at: slot)
                guard let entry = try files.entry(at: slot), folder.stamp.matches(entry) else { throw WindowsRecycleFiles.Failure.unsafe }
                try folder.keep()
                own = folder.stamp
                return entry
            }
            if placed == nil { end() }
            return placed
        }

        /// The folder is held by its identity until it is empty, and compared once
        /// more on the handle that removes it. What cannot go stays recorded.
        func removeFolder() {
            guard let own else { return }
            let files = leases.files, slot = leases.slot(copy)
            try? files.withDirectory(slot, under: leases.temporary) { found in
                guard found == own else { throw WindowsRecycleFiles.Failure.unsafe }
                for child in try files.children(of: slot) { try WorkspaceCopies().remove(child) }
            }
            try? leases.pinned { try files.erase(slot, matching: own) }
        }

        /// Drops the lease unless the recorded folder is still there. The disk
        /// decides, not whether a call before this reported a failure.
        func end() {
            guard let lease else { return }
            self.lease = nil
            defer { lease.close() }
            try? leases.pinned {
                let known = Rules.decode(try lease.read(limit: Rules.limit), name: copy)
                switch Rules.next(known, slot: leases.place(leases.slot(copy)), aside: leases.place(leases.aside(copy))) {
                case .free, .keep(.noRecord, .slot), .keep(.replaced, .slot), .keep(.notAFolder, .slot): try lease.remove()
                default: break
                }
            }
        }
    }

    // MARK: For the settings page

    /// What is there and why. Changes nothing and does not walk through a copy:
    /// the page asks on the host's main actor.
    package func leftovers() -> [Leftover] {
        var found = look()
        // The last moment of any removal refuses every access, exactly as missing
        // rights do. Only what lasts is worth a row, for three short pauses at most.
        for _ in 0..<3 where found.contains(where: { $0.issue == .denied }) {
            pause()
            let before = found
            found = look().filter { $0.issue != .denied || before.contains($0) }
        }
        return found
    }

    private func look() -> [Leftover] {
        do {
            return try pinned { try search() }
        } catch where WindowsRecycleFiles.failure(error) == .missing {
            return [] // Without a temporary folder there are no copies.
        } catch { return [Leftover(location: temporary, issue: .unsearchable)] }
    }

    private func search() throws -> [Leftover] {
        let leased = Set(try files.names(in: temporary, startingWith: DeepSeekCopyNames.leasePrefix)
            .compactMap(DeepSeekCopyNames.copy(ofLease:)))
        var found = leased.compactMap(leftover)
        for prefix in DeepSeekCopyNames.copyPrefixes + [DeepSeekCopyNames.asidePrefix] {
            for name in try files.names(in: temporary, startingWith: prefix) {
                let copy = DeepSeekCopyNames.isCopy(name) ? name : DeepSeekCopyNames.copy(ofAside: name)
                guard let copy, !leased.contains(copy), let item = unrecorded(name, of: copy) else { continue }
                found.append(item)
            }
        }
        return found.sorted { $0.location.path < $1.location.path }
    }

    private func leftover(_ copy: String) -> Leftover? {
        let slot = slot(copy), aside = aside(copy), file = record(copy)
        // The folders first. If the lease is free after that, whoever made them is gone.
        let inSlot = place(slot), inAside = place(aside)
        let known: Rules.Record
        do {
            switch try files.look(at: file, limit: Rules.limit) {
            case .none: return nil
            case .held: return Leftover(location: slot, issue: .inUse)
            case .free(let bytes): known = Rules.decode(bytes, name: copy)
            }
        } catch {
            // A folder, a link or a file with a second name is not a record.
            let kind = (try? files.entry(at: file))?.kind ?? .regular
            let isRecord = kind == .regular && WindowsRecycleFiles.failure(error) != .unsafe
            return Leftover(location: file, issue: isRecord ? issue(error) : .damagedRecord)
        }
        switch Rules.next(known, slot: inSlot, aside: inAside) {
        case .free: return nil
        case .moveAside: return Leftover(location: slot, issue: Self.refusals.issue(file) ?? .interrupted)
        case .erase: return Leftover(location: aside, issue: Self.refusals.issue(file) ?? .interrupted)
        case .keep(let issue, let spot):
            return Leftover(location: spot == .slot ? slot : spot == .aside ? aside : file, issue: issue)
        }
    }

    /// A folder that is the same before and after its lease was found missing
    /// never had one. Otherwise a run may just have begun or ended.
    private func unrecorded(_ name: String, of copy: String) -> Leftover? {
        let folder = temporary.appendingPathComponent(name, isDirectory: true)
        do {
            guard let before = try files.entry(at: folder), before.kind == .directory,
                  try files.entry(at: record(copy)) == nil, try files.entry(at: folder) == before else { return nil }
            return Leftover(location: folder, issue: .noRecord)
        } catch where WindowsRecycleFiles.failure(error) == .missing {
            return nil
        } catch { return Leftover(location: folder, issue: issue(error)) }
    }

    /// Refused removals of this process. They decide only when to look again
    /// and what the page says, never what may be removed.
    private final class Refusals: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [String: (issue: DeepSeekCopyIssue, time: Date)] = [:]
        /// Looking for readers opens every entry of a copy. One that stays
        /// blocked must not slow down each request again.
        private static let pause: TimeInterval = 600

        func issue(_ lease: URL) -> DeepSeekCopyIssue? { lock.withLock { known[lease.path]?.issue } }
        func forget(_ lease: URL) { lock.withLock { _ = known.removeValue(forKey: lease.path) } }
        func note(_ issue: DeepSeekCopyIssue, _ lease: URL, at time: Date) { lock.withLock { known[lease.path] = (issue, time) } }
        func isRecent(_ lease: URL, at now: Date) -> Bool {
            lock.withLock { known[lease.path].map { (0..<Self.pause).contains(now.timeIntervalSince($0.time)) } ?? false }
        }
    }
}
#endif
