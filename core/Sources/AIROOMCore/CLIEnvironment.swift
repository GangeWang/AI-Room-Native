import Foundation

extension PrivacyGuard {
    /// Explicit allowlist: do not inherit API keys, cookies, cloud credentials, SSH agents,
    /// DYLD injections, NODE_OPTIONS or host-app session tokens into agent processes.
    public static func cliEnvironment(
        from source: [String: String], executable: URL, home: String = CLIHost.homePath
    ) -> [String: String] {
        let allowed = ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "TERM", "NO_COLOR"]
        var env = source.filter { allowed.contains($0.key) }
        env["HOME"] = CLIHost.absoluteHome(source["HOME"]) ?? home
        env["PATH"] = ([executable.deletingLastPathComponent().path] + CommandPlan.fallbackPATH).joined(separator: CLIHost.current.pathSeparator)
        env["AIROOM_CLAUDE_DEBUG"] = "0" // Native app never enables upstream debug capture.
        // Claude Code run outside the Claude app self-updates by installing a standalone
        // copy into ~/.local. AIROOM only uses the app-bundled one, so keep it from doing that.
        // Set for every executor: only Claude Code reads it, and the source cannot override it.
        env["DISABLE_AUTOUPDATER"] = "1"
        return env
    }
}
