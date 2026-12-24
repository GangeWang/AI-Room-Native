import AIROOMFiles
import Foundation

extension PrivacyGuard {
    /// Explicit allowlist: do not inherit API keys, cookies, cloud credentials, SSH agents,
    /// DYLD injections, NODE_OPTIONS or host-app session tokens into agent processes.
    public static func cliEnvironment(
        from source: [String: String], executable: URL, home: String = CLIHost.homePath
    ) -> [String: String] {
        #if os(Windows)
        // Programs find the system, the account's folders and their own settings
        // through these. Windows does not distinguish the case of the names.
        let allowed = ["APPDATA", "COMPUTERNAME", "COMSPEC", "HOMEDRIVE", "HOMEPATH", "LANG", "LC_ALL", "LC_CTYPE", "LOCALAPPDATA",
                       "NO_COLOR", "NUMBER_OF_PROCESSORS", "OS", "PATHEXT", "PROCESSOR_ARCHITECTURE", "PROGRAMDATA", "PROGRAMFILES",
                       "SYSTEMDRIVE", "SYSTEMROOT", "TEMP", "TMP", "USERNAME", "WINDIR"]
        let given = Dictionary(source.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        var env = given.filter { allowed.contains($0.key) && !$0.value.isEmpty }
        env["USERPROFILE"] = PathRules.windows.native(CLIHost.absoluteHome(given["USERPROFILE"]) ?? home)
        // cmd and others would otherwise look for programs in the work folder first.
        env["NODEFAULTCURRENTDIRECTORYINEXEPATH"] = "1"
        #else
        let allowed = ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "TERM", "NO_COLOR"]
        var env = source.filter { allowed.contains($0.key) }
        #endif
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
