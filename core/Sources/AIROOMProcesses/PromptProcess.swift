import Foundation

private final class ProtectedBytes {
    private let lock = NSLock()
    private var data = Data()
    func store(_ next: Data) { lock.lock(); data = next; lock.unlock() }
    func snapshot() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// A one-shot child with simultaneous input, output and error handling.
/// The host owns cancellation and decides when a delivery counts.
package struct PromptProcess {
    package let executable: URL
    package let arguments: [String]
    package let directory: URL
    package let environment: [String: String]
    package let input: Data

    package init(executable: URL, arguments: [String], directory: URL, environment: [String: String], input: Data) {
        self.executable = executable
        self.arguments = arguments
        self.directory = directory
        self.environment = environment
        self.input = input
    }

    package struct Exit {
        package let status: Int32
        package let errors: Data
        package init(status: Int32, errors: Data) {
            self.status = status
            self.errors = errors
        }
    }

    package func run(launch: (ChildProcess) throws -> Void, detach: () -> Void,
                     shouldWrite: @escaping @Sendable () -> Bool, delivered: @escaping @Sendable () -> Void,
                     receive: (Data) throws -> Void) throws -> Exit {
        let process = ChildProcess(executable: executable, arguments: arguments, directory: directory, environment: environment)
        let stdin = process.input(), stdout = process.output(), stderr = process.errors()
        try launch(process)
        defer {
            detach()
            for endpoint in [stdin, stdout, stderr] { try? endpoint.close() }
        }
        let group = DispatchGroup()
        let errors = ProtectedBytes()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stderr.readDataToEndOfFile()
            errors.store(Data(data.prefix(32_768)))
            group.leave()
        }
        let writer = StdinWriter(handle: stdin, input: input, shouldWrite: shouldWrite, onWritten: delivered)
        writer.start()
        var readError: Error?
        do {
            while let chunk = try ChildProcess.readChunk(stdout, limit: 8_192), !chunk.isEmpty {
                try receive(chunk)
            }
            try receive(Data()) // EOF, before waiting for the child to exit.
        } catch {
            if process.isRunning { process.terminate() }
            readError = error
        }
        process.waitUntilExit()
        group.wait()
        writer.wait()
        if let readError { throw readError }
        return Exit(status: process.terminationStatus, errors: errors.snapshot())
    }
}
