/// Sentences the app has always saved or shown in English. A host shows them in the interface
/// language; archives and model input keep these words.
package enum RuntimeNote: String, NoteTemplate {
    // Work that was cut off, after one of the two reasons.
    case appRestarted = "Interrupted by app restart"
    case executionInterrupted = "Execution was interrupted"
    case replyInterrupted = "%@; previous result was not confirmed."
    case projectInterrupted = "%@; outcome unknown. Inspect the working copy before retrying."

    // Codex App Server and the command line programs.
    case codexNoThread = "Codex App Server did not return a thread ID"
    case codexSandboxMissing = "Codex is not using the sandbox AI Room asked for, so nothing was sent. Turn on the Windows sandbox in Codex and try again."
    case codexReplyTooLarge = "Codex output exceeds 1 MB"
    case codexTurnEnded = "Codex turn ended: %@"
    case codexPollingFailed = "Codex App Server pipe polling failed"
    case codexReadFailed = "Codex App Server stdout read failed"
    case codexEventTooLarge = "Codex App Server event exceeds %@ MB"
    case codexUnconfirmed = "Codex App Server ended without a confirmed turn. %@"
    case codexServerError = "Codex App Server: %@"
    case programExited = "CLI exited before answering"
    case programTimedOut = "CLI timed out"
    case bodySocketPathTooLong = "socket path too long"
    case bodySocketUnavailable = "cannot listen on the body socket"
    #if os(Windows)
    case bodyMuteUnsupported = "This airoom-body cannot confirm that speech is off. Use the helper included with this version of AI Room."
    #endif

    // Local storage.
    case keychainFailed = "Keychain error: %@. State was not written as plaintext."
    case stateUnreadable = "Encrypted state cannot be decoded or authenticated."
    case encryptionUnavailable = "Device encryption is unavailable. State was not written as plaintext."

    // Worded by AIROOMProcesses, which cannot import this module.
    // SavedErrorTemplateTests compares each of them with the error that says it.
    case intelOnly = "Intel-only executable is not supported; install an Apple Silicon arm64 build: %@"
    case architectureUnverified = "Cannot verify executable architecture: %@"
    case inputTimedOut = "Agent stdin did not accept the message before the write deadline."
    case inputClosed = "Agent stdin: %@."
}
