// The fixture and sibling MaterialLockCheck run as separate processes.
// Only synthetic records are opened. The plain fixture below has no device key.
import Foundation
@testable import AIROOMCore

private final class Trace: StateProtector {
    var revisions: [String] = []
    func seal(_ bytes: Data) throws -> Data {
        if let state = try? JSONDecoder().decode(SavedState.self, from: bytes) { revisions.append(state.settings.userName) }
        return bytes
    }
    func open(_ bytes: Data) throws -> Data { bytes }
}

@main struct Probe {
    enum Problem: Error { case wrong(String) }
    static func require(_ condition: Bool, _ text: String) throws {
        if !condition { throw Problem.wrong(text) }
    }
    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 2, let ms = Int(CommandLine.arguments[1]), [2_000, 6_700].contains(ms) else {
            throw Problem.wrong("unexpected mode")
        }
        try await check(milliseconds: ms, expectingTimeout: ms > 6_000)
    }
    @MainActor static func check(milliseconds: Int, expectingTimeout: Bool) async throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let token = ProcessInfo.processInfo.environment["ARCHIVE_FIXTURE"]
        let markerBytes = try Data(contentsOf: base.appendingPathComponent("owner.marker"))
        guard let token, UUID(uuidString: token) != nil, markerBytes == Data(token.utf8),
              base.lastPathComponent == "case-\(milliseconds)" else { throw Problem.wrong("unexpected fixture") }
        let root = base.appendingPathComponent("data", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let plain = Trace(), crypto = FixtureExportCrypto()
        let disk = try LocalStateStore(root: root, protector: plain, exportCrypto: crypto)
        var before = SavedState(conversations: [Conversation(agent: .claude, draft: "原稿")])
        before.settings.userName = "base"
        try disk.save(before)
        let runner = FakeCLIRunner([:])
        var errors = [Error]()
        let state = ArchiveState(persistence: disk, runner: runner) { error, _ in errors.append(error) }
        state.acceptLoadedState(before)
        var notes = [BackupReport]()
        let drafts = ChatDraftBook(state: state) { _ in ("合成草稿", []) }
        let center = BackupCenter(state: state, drafts: drafts) { notes.append($0) }
        let file = root.appendingPathComponent("transfer.airoomexport")
        let password = "fixture-only"
        try Data([1]).write(to: base.appendingPathComponent("ready"), options: .withoutOverwriting)
        let marker = root.appendingPathComponent("locked").path
        let until = ContinuousClock.now + .seconds(20)
        while !fm.fileExists(atPath: marker) {
            try require(ContinuousClock.now < until, "no child lock")
            try await Task.sleep(for: .milliseconds(10))
        }
        let start = ContinuousClock.now
        let relief = Task.detached {
            try await Task.sleep(for: .milliseconds(milliseconds))
            try Data([1]).write(to: root.appendingPathComponent("release"), options: .withoutOverwriting)
        }
        state.archive.settings.userName = "first"
        state.persist()
        drafts.changed(.claude)
        center.backup()
        let answer = center.requestExport(to: file, password: password)
        try require(answer == nil, "export claimed an outcome before acquiring the lock")
        state.archive.settings.userName = "last"
        _ = drafts.flushPending()
        state.persist()
        let returned = start.duration(to: .now)
        try await Task.sleep(for: .milliseconds(100))
        let heartbeat = start.duration(to: .now)
        try require(heartbeat < .seconds(1) && !fm.fileExists(atPath: root.appendingPathComponent("release").path) && state.writesPending, "app was blocked")
        try require(errors.isEmpty && notes.isEmpty && plain.revisions == ["base"], "early side effect")
        await disk.writes.waitUntilIdle()
        let elapsed = start.duration(to: .now)
        try await relief.value
        while !fm.fileExists(atPath: base.appendingPathComponent("released").path) {
            try require(ContinuousClock.now < until, "owner failed to leave")
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(notes.count == 2, "wrong copy report count")
        if expectingTimeout {
            try require(state.lastSaveFailed && errors.count == 2 && elapsed >= .seconds(6), "timeout missing")
            for error in errors {
                guard case ArchiveWriteError.timedOut = error else { throw Problem.wrong("wrong error") }
            }
            guard case .backupFailed(ArchiveWriteError.timedOut) = notes[0],
                  case .exportFailed(ArchiveWriteError.timedOut) = notes[1] else { throw Problem.wrong("wrong copy errors") }
            try require(plain.revisions == ["base"] && disk.backups().isEmpty && !fm.fileExists(atPath: file.path),
                        "timeout produced partial output")
            try require(state.persistConfirmed() && !state.lastSaveFailed, "live retry rejected")
        } else {
            try require(errors.isEmpty && elapsed >= .seconds(2) && !state.lastSaveFailed, "save failed")
            guard case .backedUp(let local) = notes[0], case .exported(let target) = notes[1] else {
                throw Problem.wrong("wrong copy reports")
            }
            try require(try disk.preview(local).ownerName == "first", "wrong backup")
            let exported = try disk.openPortable(target, password: password)
            try require(exported.state.settings.userName == "first" && exported.state.conversations.first?.draft == "合成草稿",
                        "wrong export")
            try require(plain.revisions == ["base", "first", "first", "last"], "wrong write order")
        }
        let final = try disk.load()
        try require(final.settings.userName == "last" && final.conversations.first?.draft == "合成草稿", "last edit lost")
        try require(runner.requests.isEmpty, "unexpected CLI request")
        print("PASS child_hold_ms=\(milliseconds) enqueue=\(returned) heartbeat=\(heartbeat) drained=\(elapsed) timed_out=\(expectingTimeout) reports=\(notes.count) revisions=\(plain.revisions) final=last draft=kept")
    }
}
