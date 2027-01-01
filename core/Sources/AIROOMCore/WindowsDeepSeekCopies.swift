#if os(Windows)
import AIROOMFiles
import Foundation

/// dsh binds sessions to their working directory. A left-over folder, an active
/// copy in another process and a third party's folder must all be left alone.
struct WindowsDeepSeekCopies {
    private let temporary: URL
    private let files: TransactionFiles
    private static let legacy: ClosedRange<UInt8> = 1...16
    private static let updates = NSLock()
    /// After a crash two members may start at the same moment. One of them could
    /// otherwise be tidying the slot that the other one has to resume in.
    private static let reservations = NSLock()
    private let leases: WindowsDeepSeekLeases
    private let clock: () -> Date
    private let extra: () -> UInt32

    init(temporary: URL, files: TransactionFiles = TransactionFiles(), clock: @escaping () -> Date = Date.init,
         extra: @escaping () -> UInt32 = { UInt32.random(in: 17...UInt32.max) },
         recycling: any DeepSeekLeaseIO = NativeDeepSeekLeaseIO()) {
        self.temporary = temporary
        self.files = files
        self.clock = clock
        self.extra = extra
        leases = WindowsDeepSeekLeases(temporary: temporary, files: recycling, clock: clock)
    }

    func reserve(for attempt: CLIAttempt) throws -> CLICopy {
        let key = DeepSeekHarness.copyKey(member: attempt.member, folder: attempt.cwd)
        let scope = attempt.member.rawValue + "\0" + attempt.cwd.standardizedFileURL.path
        let resume = attempt.options.session?.resumeID
        let candidates: [UInt32]
        if let resume {
            // Never try a resume token in some other directory. No command has
            // run yet, so the runner may safely start over with the full prompt.
            guard let slot = try? route(resume, scope: scope) else { throw SessionUnavailable() }
            candidates = [slot]
        } else {
            // Avoid a scan of the temp directory. If all the old names are
            // taken, try a bounded number of fresh names in a much larger space.
            candidates = Array(0...16) + (0..<8).map { _ in extra() }
        }
        // One removal for the whole request, in the slot it wants or elsewhere.
        var removals = 1
        func find(leased: Bool) throws -> CLICopy? {
            for slot in candidates {
                try attempt.cancellation.check()
                let copy = CLICopy(temporary: temporary, deepSeekKey: key, alternate: slot, rememberSession: { id in
                    (try? route(id, scope: scope, save: slot)) == slot
                })
                var lease: WindowsDeepSeekLeases.Claim?
                if leased {
                    lease = leases.claim(copy.storage.lastPathComponent, for: attempt.cwd, removals: &removals, insists: resume != nil)
                    if lease == nil { continue }
                }
                do {
                    if try copy.reserve(source: attempt.cwd, cancellation: attempt.cancellation, lease: lease) { return copy }
                } catch is WindowsCopyBudget where resume == nil && (1...16).contains(slot) {
                    // A numbered legacy slot needs one or two more characters
                    // than a fresh ax- name. Only new sessions may change slots.
                    continue
                }
            }
            return nil
        }
        let found = try Self.reservations.withLock { () throws -> CLICopy? in
            if let copy = try find(leased: true) {
                if removals > 0 { leases.sweep(sparing: attempt.cwd) }
                return copy
            }
            // Without a lease the copy may be left behind, but the request still runs.
            return try find(leased: false)
        }
        if let found { return found }
        if resume != nil { throw SessionUnavailable() }
        throw WorkspaceError.unsafeFile(FailureNote.copyExists.text())
    }

    /// Read-only compatibility with the four old 41-byte hint candidates.
    func hints(for session: String) -> [URL] {
        ContentHash.sha256(Data(session.utf8)).prefix(4).map {
            temporary.appendingPathComponent("airoom-dsh-slot-\($0)", isDirectory: false)
        }
    }

    func route(_ session: String, scope: String, save: UInt32? = nil) throws -> UInt32 {
        try Self.updates.withLock {
            if let old = try legacyRoute(session, scope: scope) { return old }
            let root = try WorkspaceRoot(temporary)
            let hints = DeepSeekCopyHints(now: clock()) { name in
                let old = try root.preference(name)
                return .init(bytes: old?.data) { try root.savePreference($0, at: name, replacing: old) }
            }
            return try hints.route(session, scope: scope, save: save)
        }
    }

    private func legacyRoute(_ session: String, scope: String) throws -> UInt32? {
        let tag = ContentHash.sha256(Data(session.utf8)).prefix(8)
        func record(_ slot: UInt8) -> Data {
            let binding = Data((scope + "\0" + session + "\0" + String(slot)).utf8)
            return tag + Data([slot]) + ContentHash.sha256(binding)
        }
        for url in hints(for: session) {
            guard let entry = try files.entry(at: url) else { continue }
            guard entry.kind == .regular else { throw SessionUnavailable() }
            // Read at most the 41-byte record and one byte to detect trailing data.
            let data = try WorkspaceRoot(temporary).read(url.lastPathComponent, offset: 0, count: 42)
            guard data.count == 41, try files.entry(at: url) == entry else { throw SessionUnavailable() }
            if !data.starts(with: tag) { continue }
            let slot = data[8]
            guard Self.legacy.contains(slot), data == record(slot) else { throw SessionUnavailable() }
            return UInt32(slot)
        }
        return nil
    }
}
#endif
