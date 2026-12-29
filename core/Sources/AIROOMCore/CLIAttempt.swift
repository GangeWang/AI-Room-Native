import AIROOMFiles
import AIROOMProcesses
import Foundation

/// The choice of executor is fixed for one attempt, including a worker
/// override. A rejected resume creates a new attempt with the same cancellation.
struct CLIAttempt {
    let member: MemberID
    let binary: URL
    let cwd: URL
    let prompt: String
    let language: InterfaceLanguage
    let access: ExecutionAccess
    let options: CLIRunOptions
    let cancellation: CLIRunCancellation
    let delivered: @Sendable () -> Void
    let onUpdate: (String) -> Void

    var environment: [String: String] {
        PrivacyGuard.cliEnvironment(from: CLIHost.environment, executable: binary)
    }

    func staged(_ backend: any StagedCLI) throws -> CLIRunResult {
        if !backend.agent.acceptsFiles, let file = options.attachments.first {
            throw AttachmentError.filesNotSupported(file.attachment.fileName)
        }
        let copy: CLICopy? = if access.editsInPlace { nil } else { try backend.copy(for: self) }
        defer { copy?.remove() }
        let folder = try copy?.prepare(source: cwd, cancellation: cancellation) ?? cwd
        try cancellation.check()
        #if os(Windows)
        try WindowsCopyBudget.check(directory: folder)
        var result = try backend.run(self, in: folder)
        // Keep a successful reply even when the next turn will need a full prompt.
        if let copy, let id = result.sessionID, !copy.rememberSession(id) { result.sessionID = nil }
        return result
        #else
        return try backend.run(self, in: folder)
        #endif
    }

    func submit(_ agent: Executor, in directory: URL, input: Data, environment: [String: String],
                patch: URL? = nil, stream: CLIStream) throws -> CLIRunResult {
        let shielded = access.editsInPlace ? nil : cwd.path
        if let path = CommandPlan.unshieldablePath(for: agent, access: access, options: options, shielded: shielded) {
            throw NativeCLIError.invalidWorkspace(path)
        }
        var args = CommandPlan.arguments(for: agent, access: access, options: options, patch: patch?.path, shielded: shielded)
        #if os(Windows)
        // A project with many entries has more read rules than a Windows command line can hold.
        var settingsFile: URL?
        defer { if let settingsFile { try? FileManager.default.removeItem(at: settingsFile) } }
        if agent == .claude, let index = args.firstIndex(of: "--settings"), index + 1 < args.count {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-settings-\(UUID().uuidString).json")
            try Data(args[index + 1].utf8).write(to: file, options: .withoutOverwriting)
            settingsFile = file
            args[index + 1] = PathRules.windows.native(file.path)
        }
        #endif
        let command = PromptProcess(executable: binary, arguments: args, directory: directory,
                                    environment: environment, input: input)
        var parser = CLIEventAccumulator(agent: agent)
        var buffer = Data()
        let exit: PromptProcess.Exit
        do {
            exit = try stream.run(command, cancellation, delivered) { chunk in
                buffer.append(chunk)
                while let idx = buffer.firstIndex(of: 0x0A) {
                    let bytes = buffer.prefix(upTo: idx)
                    buffer.removeSubrange(...idx)
                    let line = String(decoding: bytes, as: UTF8.self)
                    if let text = parser.consume(line: line) { onUpdate(PrivacyGuard.redact(text)) }
                }
                let oversized = buffer.count > 4 * 1_024 * 1_024
                if (chunk.isEmpty || oversized), !buffer.isEmpty,
                   let text = parser.consume(line: String(decoding: buffer, as: UTF8.self)) {
                    onUpdate(PrivacyGuard.redact(text))
                }
                if oversized {
                    throw NativeCLIError.processFailed(FailureNote.lineTooLong.text())
                }
            }
        } catch {
            try cancellation.check()
            throw error
        }
        try cancellation.check()
        if exit.status != 0 || parser.failure != nil {
            let stderrText = String(decoding: exit.errors, as: UTF8.self)
            if let resumeID = options.session?.resumeID, parser.rejectedSession(resumeID, stderr: stderrText) {
                throw SessionUnavailable()
            }
            let message = parser.failure ?? stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NativeCLIError.processFailed(
                FailureNote.programExited.text(agent.rawValue, "\(exit.status)", String(PrivacyGuard.redact(message).prefix(2_000))))
        }
        return try parser.result(resumeID: options.session?.resumeID, requestedModel: options.model, language: language)
    }
}

struct CLIStream: Sendable {
    let run: @Sendable (PromptProcess, CLIRunCancellation, @escaping @Sendable () -> Void, (Data) throws -> Void) throws -> PromptProcess.Exit

    static let system = CLIStream { command, cancellation, delivered, receive in
        try command.run(launch: cancellation.launch, detach: cancellation.detach,
                        shouldWrite: { !cancellation.isCancelled }, delivered: delivered, receive: receive)
    }
}
