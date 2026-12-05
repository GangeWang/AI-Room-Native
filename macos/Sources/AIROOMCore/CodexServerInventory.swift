import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A short-lived Codex process. Startup proceeds only after a complete output
/// stream and a successful process exit have both arrived before the deadline.
final class CodexServerInventory: @unchecked Sendable {
    private let lock = NSLock()
    private let changed = DispatchSemaphore(value: 0)
    private var output = Data()
    private var reachedEOF = false
    private var exitStatus: Int32?
    private var cancelled = false

    func read(binary: URL, cwd: URL, timeout: TimeInterval) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try self.readProcess(binary: binary, cwd: cwd, timeout: timeout) })
                }
            }
        } onCancel: {
            cancel()
        }
    }

    func cancel() {
        let wake = lock.withLock {
            guard !cancelled else { return false }
            cancelled = true
            return true
        }
        if wake { changed.signal() }
    }

    private func readProcess(binary: URL, cwd: URL, timeout: TimeInterval) throws -> Data {
        if lock.withLock({ cancelled }) { throw CancellationError() }
        let deadline = DispatchTime.now() + max(0.1, timeout)
        let process = Process()
        process.executableURL = binary
        process.currentDirectoryURL = cwd
        process.arguments = ["-c", "features.plugins=false", "mcp", "list", "--json"]
        process.environment = PrivacyGuard.cliEnvironment(from: ProcessInfo.processInfo.environment, executable: binary)
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { [self] child in
            lock.withLock { exitStatus = child.terminationStatus }
            changed.signal()
        }
        reader.readabilityHandler = { [self] handle in
            let chunk = handle.availableData
            lock.withLock {
                if chunk.isEmpty { reachedEOF = true }
                else { output.append(chunk) }
            }
            if chunk.isEmpty { handle.readabilityHandler = nil }
            changed.signal()
        }
        defer {
            reader.readabilityHandler = nil
            if process.isRunning {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        do { try process.run() }
        catch { throw AgentSessionError.serverListFailed }
        try? pipe.fileHandleForWriting.close()

        repeat {
            let state = lock.withLock { (cancelled, exitStatus, reachedEOF, output) }
            if state.0 { throw CancellationError() }
            if let status = state.1 {
                guard status == 0 else { throw AgentSessionError.serverListFailed }
                if state.2 { return state.3 }
            }
        } while changed.wait(timeout: deadline) == .success && DispatchTime.now() < deadline
        throw AgentSessionError.serverListTimedOut(Int(timeout.rounded(.up)))
    }
}
