#if os(Windows)
import AIROOMFiles
import Foundation

/// dsh binds sessions to their working directory. A left-over folder, an active
/// copy in another process and a third party's folder must all be left alone.
struct WindowsDeepSeekCopies {
    private let temporary: URL
    private let files: TransactionFiles
    private static let alternates: ClosedRange<UInt8> = 1...16

    init(temporary: URL, files: TransactionFiles = TransactionFiles()) {
        self.temporary = temporary
        self.files = files
    }

    func reserve(for attempt: CLIAttempt) throws -> CLICopy {
        let key = DeepSeekHarness.copyKey(member: attempt.member, folder: attempt.cwd)
        let scope = attempt.member.rawValue + "\0" + attempt.cwd.standardizedFileURL.path
        let resume = attempt.options.session?.resumeID
        let candidates: [UInt8]
        if let resume {
            // Never try a resume token in some other directory. No command has
            // run yet, so the runner may safely start over with the full prompt.
            guard let slot = try? route(resume, scope: scope) else { throw SessionUnavailable() }
            candidates = [slot]
        } else {
            candidates = [0] + Array(Self.alternates)
        }
        for slot in candidates {
            try attempt.cancellation.check()
            let copy = CLICopy(temporary: temporary, deepSeekKey: key, alternate: slot, rememberSession: { id in
                (try? route(id, scope: scope, save: slot)) == slot
            })
            if try copy.reserve(source: attempt.cwd, cancellation: attempt.cancellation) { return copy }
        }
        if resume != nil { throw SessionUnavailable() }
        throw WorkspaceError.unsafeFile(FailureNote.copyExists.text())
    }

    /// Four possible buckets per session, 256 files maximum in the user's
    /// temporary directory. No path, credential, prompt or session ID is stored.
    func hints(for session: String) -> [URL] {
        ContentHash.sha256(Data(session.utf8)).prefix(4).map {
            temporary.appendingPathComponent("airoom-dsh-slot-\($0)", isDirectory: false)
        }
    }

    /// Only alternate locations need a hint. Bind the slot to the session,
    /// member and source. The contents can never supply a filesystem path.
    private func route(_ session: String, scope: String, save: UInt8 = 0) throws -> UInt8 {
        let tag = ContentHash.sha256(Data(session.utf8)).prefix(8)
        func record(_ slot: UInt8) -> Data {
            let binding = Data((scope + "\0" + session + "\0" + String(slot)).utf8)
            return tag + Data([slot]) + ContentHash.sha256(binding)
        }
        var available: URL?
        for url in hints(for: session) {
            guard let entry = try files.entry(at: url) else {
                if available == nil { available = url }
                continue
            }
            guard entry.kind == .regular else { throw SessionUnavailable() }
            // Read at most the 41-byte record and one byte to detect trailing data.
            let data = try WorkspaceRoot(temporary).read(url.lastPathComponent, offset: 0, count: 42)
            guard data.count == 41, try files.entry(at: url) == entry else { throw SessionUnavailable() }
            if !data.starts(with: tag) { continue }
            let slot = data[8]
            guard Self.alternates.contains(slot), data == record(slot) else { throw SessionUnavailable() }
            return slot
        }
        guard save != 0 else { return 0 }
        guard Self.alternates.contains(save), let available else { throw SessionUnavailable() }
        // Never replace an existing file, even if another process raced the scan.
        try files.writeNew(record(save), to: available)
        return try route(session, scope: scope)
    }
}
#endif
