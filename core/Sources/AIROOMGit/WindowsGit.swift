#if os(Windows)
import AIROOMProcesses
import Foundation

/// Runs one command in a job, with input, both outputs and exit under one deadline.
enum WindowsGit {
    /// Git for Windows, for everyone or for this account, then absolute PATH
    /// entries. The current folder is never searched: it can hold a member's files.
    static func installed(in environment: [String: String] = ProcessInfo.processInfo.environment,
                          exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        let environment = Dictionary(environment.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        let folders = ["PROGRAMFILES", "PROGRAMW6432", "PROGRAMFILES(X86)"].compactMap { environment[$0].map { $0 + "\\Git\\cmd" } }
            + [environment["LOCALAPPDATA"].map { $0 + "\\Programs\\Git\\cmd" }].compactMap { $0 }
            + (environment["PATH"] ?? "").split(separator: ";").map(String.init)
        return folders.filter { $0.dropFirst().hasPrefix(":\\") || $0.dropFirst().hasPrefix(":/") }
            .map { $0 + "\\git.exe" }.first(where: exists).map { URL(fileURLWithPath: $0, isDirectory: false) }
    }

    static func run(_ executable: URL, _ arguments: [String], in directory: URL, input: Data,
                    environment: [String: String], timeout: TimeInterval) throws -> GitResult {
        let child = ChildProcess(executable: executable, arguments: arguments, directory: directory, environment: environment)
        let stdin = child.input(), readers = [child.output(), child.errors()]
        let finished = DispatchSemaphore(value: 0)
        child.onExit { _ in finished.signal() }
        let deadline = DispatchTime.now() + timeout
        do { try child.run() }
        catch {
            for handle in [stdin] + readers { try? handle.close() }
            throw error
        }
        let writer = StdinWriter(handle: stdin, input: input, onWritten: {})
        writer.start()
        let outputs = Outputs(count: readers.count), drained = DispatchGroup()
        for (index, reader) in readers.enumerated() {
            DispatchQueue.global(qos: .userInitiated).async(group: drained) {
                outputs.store(reader.readDataToEndOfFile(), at: index)
                try? reader.close()
            }
        }
        defer {
            // The pipes end with the job, so neither side waits for long.
            child.terminate()
            drained.wait()
            writer.wait()
        }
        guard drained.wait(timeout: deadline) == .success, finished.wait(timeout: deadline) == .success else {
            // Git removes its index and ref locks when it is interrupted, not when it is ended.
            if child.interrupt() { _ = finished.wait(timeout: .now() + 1) }
            throw GitRunError.timedOut(arguments)
        }
        return GitResult(status: child.terminationStatus, stdout: outputs[0], stderr: String(decoding: outputs[1], as: UTF8.self))
    }

    private final class Outputs: @unchecked Sendable {
        private let lock = NSLock()
        private var data: [Data]
        init(count: Int) { data = Array(repeating: Data(), count: count) }
        func store(_ value: Data, at index: Int) { lock.withLock { data[index] = value } }
        subscript(index: Int) -> Data { lock.withLock { data[index] } }
    }
}
#endif
