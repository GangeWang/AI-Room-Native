import AIROOMCore
import Foundation

extension BilingualPresentation {
    /// The app's own wording of a failure, in the interface language. A program's or a server's
    /// own message is never translated.
    package func failure(_ saved: String) -> String { FailurePresentation(language: language).text(saved) }

    package func failure(_ error: any Error) -> String { ErrorPresentation(language: language).text(error) }
}

/// Recognizes a saved failure by its sentence. Most were saved in Chinese; RuntimeNote's in English.
private struct FailurePresentation: BilingualPresentation {
    let language: InterfaceLanguage

    /// "X 執行失敗" also fits a sentence a server may send. Take it only for a program the app runs.
    private static let programs = Set(Executor.allCases.map(\.rawValue) + ["Claude", "DeepSeek Harness", "Codex App Server"])

    func text(_ saved: String) -> String {
        if let match = FailureNote.read(saved, among: FailureNote.allCases), let text = run(match.note, match.details) { return text }
        if let match = CommandFailureNote.read(saved, among: CommandFailureNote.allCases) {
            return pick(saved, CommandFailurePresentation.english(match.note, match.details))
        }
        if let text = AgentNotePresentation(language: language).text(saved, among: AgentNote.startFailures) { return text }
        guard language == .zhTW, let match = RuntimeNote.read(saved, among: RuntimeNote.allCases) else { return saved }
        return RuntimeNotePresentation.chinese(match.note, match.details) ?? saved
    }

    private func run(_ note: FailureNote, _ d: [String]) -> String? {
        switch note {
        case .programExited, .programFailedBecause, .programFailed, .turnIncomplete, .unreadableReply:
            guard Self.programs.contains(d[0]) else { return nil }
        default: break
        }
        guard language == .zhTW else { return english(note, d) }
        // These two were saved in both languages at once.
        if [.secretInPrompt, .privatePath].contains(note), let english = note.text(d).range(of: " / ", options: .backwards) {
            return String(note.text(d)[..<english.lowerBound])
        }
        // The sentence is Chinese already. The reason inside it may not be.
        guard let reason = [FailureNote.programExited: 2, .programFailedBecause: 1, .imageFailedBecause: 0][note] else { return note.text(d) }
        var details = d
        details[reason] = text(d[reason])
        return note.text(details)
    }

    /// Usually the file's path, which stays as it is even when it reads like one of the app's sentences.
    private func copyDetail(_ detail: String) -> String {
        [FailureNote.copyInsideProject, .copyExists].contains { $0.rawValue == detail } ? text(detail) : detail
    }

    private func english(_ note: FailureNote, _ d: [String]) -> String {
        switch note {
        case .stopped: "Stopped"
        case .noAnswer: "No reply"
        case .claudeMissing: "Couldn't find Claude Code. Open the Code tab in Claude Desktop once to install it, or set the full path to claude in Settings."
        case .deepSeekMissing: "Couldn't find DeepSeek Harness. Install DeepSeek Harness.app, or set the full path to dsh in Settings."
        case .programMissing: "Couldn't find \(d[0]). Use the codex-cli bundled with ChatGPT.app or Codex.app, or set the full path in Settings."
        case .programUnknown: UnavailableProgramError(language: .english).message
        case .programUnsupported: UnavailableProgramError(name: d[0], language: .english).message
        case .bodyUnsupported: "\(d[0]) can't control a body in a live show. Only Claude Code and Codex can."
        case .workFolderMissing: "The working folder does not exist: \(d[0])"
        case .projectPromptTooLong: "The complete project request exceeds 30,000 characters. Nothing was sent. Shorten the request or split the task."
        case .planRevisionTooLong: "Even without background, the revision and remaining tasks cannot fit within 30,000 characters. Nothing was sent. The previous plan and request were kept. Shorten the request or finish a round as planned before revising."
        case .invalidPrompt: "Enter a message (up to 30,000 characters)."
        case .unreadableReply: "\(d[0]) returned no readable reply. The request was not sent again."
        case .conversationLost: "The earlier CLI conversation can't be continued."
        #if os(Windows)
        case .antigravityUnconfirmed: Antigravity.unconfirmedReply(in: .english)
        #endif
        case .lineTooLong: "The CLI sent a line that was too long, so the run was stopped."
        case .programExited: "\(d[0]) failed (exit \(d[1])): \(text(d[2]))"
        case .programFailedBecause: "\(d[0]) failed: \(text(d[1]))"
        case .programFailed: "\(d[0]) failed"
        case .turnIncomplete: "\(d[0]) did not complete this turn (\(d[1] == "未知狀態" ? "unknown status" : d[1]))"

        case .geminiSilent: NativeCLIError.geminiNoResponse(.english).localizedDescription
        case .codexQuota: "Codex ran out of quota: \(d[0])"
        case .codexIdle: "Codex App Server has been silent for \(d[0]) min. This turn was not confirmed and will not be sent again automatically."
        case .codexTooLong: "This Codex App Server turn has run for \(d[0]) min without finishing. It was not confirmed and will not be sent again automatically."
        case .codexNoSession: "Codex returned no session."

        case .zcodeSignInUnsupported: "ZCode now encrypts its sign-in in a new format (from ZCode 4 the key is in the Keychain). AIROOM can't read it yet, so ZCode members are unavailable."
        case .zcodeSignedOut: "ZCode is not signed in. Sign in to Z.AI in the ZCode desktop app first."
        case .zcodeNoReply: "ZCode did not answer \(d[1]) within \(d[0]) s"
        case .zcodeEndedDuring: "ZCode ended without answering \(d[0])"
        case .zcodeEnded: "ZCode has ended"
        case .zcodeError: "ZCode reported an error"
        case .zcodeModelFailed: "The model request in this ZCode turn failed (prompt_failed)"
        case .zcodeNoSession: "ZCode returned no session ID"
        case .zcodeEndedBeforeReply: "ZCode ended before replying"
        case .zcodeTimedOut: "ZCode did not finish within an hour"
        case .zcodeReplyTooLarge: "A message from ZCode was too large. Start a new topic or attach fewer files at a time."
        case .zcodeUnverifiable: "Couldn't match the continued ZCode message. Check the original conversation, then try again."
        case .zcodeAttachmentUnreadable: "ZCode can't read this attachment. Attach it again: \(d[0])"
        case .zcodeAttachmentIncomplete: "This ZCode attachment is incomplete. Attach it again: \(d[0])"
        case .zcodeAttachmentFailed: "ZCode can't read the attachment \(d[0]). This turn was not sent again."
        case .zcodeAttachmentUnconfirmed: "Couldn't confirm that ZCode received \(d[0]). This turn was not sent again."

        case .transferredAttachments: "An attachment import was interrupted before this data was moved. Keep the original data and reimport a complete password-protected export that includes all affected attachments."
        case .unpublishedAttachment: "Some local attachments are temporarily unavailable because recovery is incomplete. Keep the data folder and backups. Close apps using the files, check write permissions and free space, then reopen AI Room. If recovery still fails, keep the original files and seek assistance."
        case .attachmentFolderRedirected: "The attachments folder is a link or is not a regular folder. Keep the original files and move the attachments back to a regular attachments folder in the data directory."
        case .fileUnsupported: "Unsupported file type: \(d[0]) (attach images, PDF or text files)"
        case .fileNotText: "Unsupported file type: \(d[0]) (this member accepts text files only)"
        case .fileTooLarge: "The file is too large: \(d[0])"
        case .imageUnreadable: "Can't read the image \(d[0]). It may be incomplete or damaged. Attach it again."
        case .imageTooManyPixels: "The image is too large: \(d[0]) (up to \(Int(d[1]).map { "\($0 / 100)" } ?? d[1]) megapixels). Make it smaller and attach it again."
        case .tooManyFiles: "Each message can have up to \(d[0]) attachments."
        case .filesNotAccepted: "This member's program accepts text only and can't read images or PDF: \(d[0]). Attach a text file, or ask Claude, Codex, Gemini or GLM."
        case .pdfUnreadable: "The PDF can't be opened or drawn. Check the file and try again."
        case .pdfLocked: "The PDF is locked. Unlock it before attaching it."
        case .pdfTooManyPages: "Codex can process up to \(d[0]) PDF pages per turn. Attach them in parts."
        case .pdfTooLarge: "The PDF or its rendered pages are too large. Split or compress it and try again."

        case .imageQuota: "Codex ran out of image quota. Try again after it resets."
        case .imageFailedBecause: "Codex did not finish the image: \(text(d[0]))"
        case .imageFailed: "Codex did not finish the image."
        case .imageEmpty: "Codex returned no image."
        case .imageTooLarge: "The generated image is over 20 MB and was not saved."
        case .imageMalformed: "The generated image is incomplete and was not saved."
        case .imageTypeUnsupported: "The returned file is not a PNG, JPG or WebP image and was not saved."
        case .imageOutsideStore: "Codex reported an image outside its own folder. It was not read."

        case .fileToFolder: "A folder cannot replace the file at “\(d[0])”. Nothing was written. Give the new folder a different name and try again."
        case .folderToFile: "A file cannot replace the folder at “\(d[0])”. Nothing was written. Give the new file a different name and try again."
        case .copyUnsafeFile: "Symbolic links, special files and unsafe paths are not allowed: \(copyDetail(d[0]))"
        case .copyInsideProject: "The project and its work copies cannot contain each other"
        case .copyExists: "This workspace already exists and was not overwritten"
        case .copyTooLarge: "The project is over the safe copy limit: \(d[0])"
        case .copyPathTooLong: "The Windows working copy path is \(d[0]) \(d[0] == "1" ? "character" : "characters") too long. Shorten the path and try again. File: \(d[1])"
        case .copyMissing: "Couldn't find the workspace: \(d[0])"
        case .originalChanged: "The original folder has changed. Nothing was written: \(d[0])"
        case .copyUnreported: "This round's copy has changes its report does not list. Nothing was written. Return the round so the members can go over it: \(d[0])"
        case .recoveryPending: "The workspace has an unfinished recovery record: \(d[0])"
        case .undoNeedsSelection: "Select the files to revert first."
        case .wrongPhase: "This is not available in the current state."
        case .previewMissing: "(No file on this side: it was added or deleted)"
        case .previewHidden: "(Binary or too long to show)"
        case .secretInPrompt: "Possible API key, token or private key found. Remove it before sending."
        case .privatePath: "Access to a private file was blocked: \(d[0])"
        case .programUntrusted: "The program's origin can't be verified, so it was not run: \(d[0])"

        case .planUnreadable: "The lead's plan is not readable JSON. Ask for a new one."
        case .planEmpty: "The plan has no rounds or tasks."
        case .planUnknownMember: "The plan assigns a task to someone who is not in this project: \(d[0])"
        case .planUnknownRound: "A task points to a round that does not exist: \(d[0])"
        case .planTooLarge: "The plan is too large (up to 20 rounds and 60 tasks). Ask for a shorter one."
        case .roundTooLarge:
            "Merging this task would exceed the round’s file count or total size limit. Earlier changes and this task’s copy are intact. Ask the member to reduce the scope before continuing."
        case .taskCopyConflict:
            "The reduced round conflicts with pending edits (\(d[0])). The round is intact and the task copy was backed up. Choose Continue to redo this task on the latest copy. Backup: \(d[1])"
        case .taskConflict:
            "Another task in this round changed the same file (\(d[0].replacingOccurrences(of: "、", with: ", "))), so this one was not merged. Click Continue to redo it on the latest copy."
        }
    }
}
