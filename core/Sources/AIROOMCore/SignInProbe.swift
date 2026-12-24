import Foundation

/// How AIROOM learns whether a program is signed in, without reading its credentials.
/// Every program states its own way here.
enum SignInProbe {
    /// The program's own status command.
    case status([String])
    /// The program has no status command; being able to list models means it is signed in.
    case modelList([String])
    /// No CLI launch: only whether the desktop app saved a sign-in under this home.
    case savedSignIn((_ home: String) -> OfficialCLIStatus)

    /// Nil for a program AIROOM does not support.
    init?(_ agent: Executor) {
        switch agent {
        case .claude: self = .status(["auth", "status"])
        case .codex: self = .status(["login", "status"])
        case .antigravity: self = .modelList(["models"])
        // DSH has no status command: its key is saved by the DeepSeek Harness app.
        // Only the credential file's presence is checked, never its contents.
        case .deepseek:
            self = .savedSignIn { DeepSeekHarness.hasSavedCredentials(home: $0) ? .authenticated : .notLoggedIn }
        case .zcode:
            self = .savedSignIn { home in
                // Keep both checks on the same injected home and off the settings view's render path.
                let directory = URL(fileURLWithPath: home, isDirectory: true)
                if ZCode.isSignedIn(home: directory) { return .authenticated }
                return ZCode.hasUnreadableSignIn(home: directory) ? .unreadableSignIn : .notLoggedIn
            }
        case .unavailable: return nil
        }
    }
}
