import Foundation
import XCTest
@testable import AIROOMCore

final class CLIPlatformTests: XCTestCase {
    private func scratch() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("airoom-platform-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testUnsupportedPlatformRejectsAutomaticAndConfiguredExecutablesBeforeIO() throws {
        let platform = UnsupportedCLIPlatform(system: "Windows")
        let root = try scratch()
        let file = root.appendingPathComponent("codex.exe")
        try Data("fixture".utf8).write(to: file)
        for path in ["", file.path] {
            XCTAssertThrowsError(try CommandPlan.resolveExecutable(agent: .codex, settings: NativeSettings(codexPath: path),
                environment: ["PATH": root.path], home: root.path, platform: platform)) {
                XCTAssertEqual($0 as? CLIPlatformError, .unsupportedDiscovery("Windows"))
            }
        }
        let folder = root.appendingPathComponent("login")
        for agent in Executor.allCases {
            XCTAssertThrowsError(try LoginScript.write(agent: agent, executable: file, in: folder, platform: platform)) {
                XCTAssertEqual($0 as? CLIPlatformError, .unsupportedLogin("Windows", agent))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testMacLayoutPreservesInstallerPriorityAndFallbackOrder() throws {
        let platform = MacCLIPlatform()
        let paths = platform.candidates(for: .codex, configured: "", environment: ["PATH": "/custom"], home: "/Users/fixture")
        XCTAssertEqual(paths.first, "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex")
        XCTAssertEqual(Array(paths.suffix(10)), ["/custom/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            "/usr/bin/codex", "/bin/codex", "/opt/local/bin/codex", "/Users/fixture/.local/bin/codex",
            "/Users/fixture/bin/codex", "/Users/fixture/.npm-global/bin/codex", "/Users/fixture/.bun/bin/codex"])
        let cli = URL(fileURLWithPath: "/opt/fixture")
        let deepSeek = platform.login(agent: .deepseek, executable: cli, language: .zhTW)
        XCTAssertTrue(deepSeek.contents.contains("open -a 'DeepSeek Harness'"))
        XCTAssertTrue(platform.login(agent: .zcode, executable: cli, language: .zhTW).contents.contains("open -a 'ZCode'"))
        #if os(macOS)
        XCTAssertEqual(CommandPlan.fallbackPATH, platform.fallbackPATH)
        XCTAssertEqual(CommandPlan.bundledCodexPaths(home: "/Users/fixture"), Array(paths.dropLast(10)))
        XCTAssertEqual(CommandPlan.bundledDeepSeekPaths(home: "/Users/fixture"),
                       MacExecutableLayout.bundledDeepSeekPaths(home: "/Users/fixture"))
        XCTAssertEqual(ZCode.appCandidates(home: "/Users/fixture"), MacExecutableLayout.zcodePaths(home: "/Users/fixture"))
        XCTAssertEqual(ZCode.nodeCandidates(home: "/Users/fixture"), MacExecutableLayout.nodePaths(home: "/Users/fixture"))
        XCTAssertEqual(CLIHost.homePath, NSHomeDirectory())
        XCTAssertEqual(CLIHost.homeDirectory, FileManager.default.homeDirectoryForCurrentUser)
        for agent in Executor.allCases {
            XCTAssertEqual(LoginScript.contents(agent: agent, executable: cli),
                           platform.login(agent: agent, executable: cli, language: .zhTW).contents)
        }
        #else
        XCTAssertTrue(CommandPlan.bundledClaudePaths().isEmpty)
        XCTAssertTrue(CommandPlan.bundledCodexPaths().isEmpty)
        XCTAssertTrue(CommandPlan.bundledDeepSeekPaths().isEmpty)
        XCTAssertTrue(ZCode.appCandidates().isEmpty)
        #endif
    }

    func testAConfiguredMacAppResolvesToItsOwnProgramOnly() {
        let platform = MacCLIPlatform()
        let expected: [(Executor, String, String)] = [
            (.codex, "/x/CodexCLI.app", "/x/CodexCLI.app/Contents/MacOS/codex"), (.codex, "/x/Other.app", "/x/Other.app"),
            (.claude, "/x/claude.app", "/x/claude.app/Contents/MacOS/claude"),
            (.claude, "/x/ClaudeCode.app", "/x/ClaudeCode.app/Contents/MacOS/claude"), (.claude, "/x/Other.app", "/x/Other.app"),
            (.zcode, "/x/Renamed.app", "/x/Renamed.app/Contents/MacOS/ZCode"), (.zcode, "/x/zcode", "/x/zcode"),
            (.deepseek, "/x/claude.app", "/x/claude.app"), (.antigravity, "/x/claude.app", "/x/claude.app")]
        for (program, configured, path) in expected {
            XCTAssertEqual(platform.candidates(for: program, configured: configured, environment: [:], home: "/h"), [path], configured)
        }
    }

    func testWhatEachProgramDoesDifferentlyWithFilesAndSignIn() {
        let resent = Dictionary(uniqueKeysWithValues: (Executor.allCases + [.unavailable]).map { program in
            (program, [AttachmentKind.image, .pdf, .text].filter(program.resendsEarlierFile))
        })
        XCTAssertEqual(resent, [.claude: [.image, .pdf], .antigravity: [.image, .pdf], .codex: [.image],
                                .zcode: [], .deepseek: [], .unavailable: []])
        XCTAssertEqual(Executor.allCases.filter(\.signsInInDesktopApp), [.deepseek, .zcode])
        XCTAssertFalse(Executor.unavailable.signsInInDesktopApp)
        XCTAssertFalse(Executor.unavailable.acceptsFiles)
    }

    func testLinuxLookupKeepsOnlyAbsolutePathComponentsAndUsesTheGivenHome() {
        let platform = LinuxCLIPlatform()
        let env = ["PATH": ":relative:.:/first::/second"]
        XCTAssertEqual(platform.candidates(for: .claude, configured: "", environment: env, home: "/home/test"),
            ["/first/claude", "/second/claude", "/usr/local/bin/claude", "/usr/bin/claude",
             "/bin/claude", "/home/test/.local/bin/claude", "/home/test/bin/claude"])
        XCTAssertEqual(platform.candidates(for: .claude, configured: "~/tools/claude", environment: env, home: "/home/test"),
                       ["/home/test/tools/claude"])
        XCTAssertEqual(platform.candidates(for: .codex, configured: "/opt/CodexCLI.app", environment: env, home: "/home/test"),
                       ["/opt/CodexCLI.app"])
    }

    func testLinuxOnlyOffersLoginForInteractiveCLIs() throws {
        let platform = LinuxCLIPlatform()
        let root = try scratch()
        let cli = root.appendingPathComponent("fixture")
        let folder = root.appendingPathComponent("login")
        for agent in [Executor.deepseek, .zcode] {
            XCTAssertThrowsError(try LoginScript.write(agent: agent, executable: cli, in: folder, platform: platform)) {
                XCTAssertEqual($0 as? CLIPlatformError, .unsupportedLogin("Linux", agent))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// The installers' folders, the newest version first, on a made-up account.
    func testWindowsLookupFindsWhatTheDesktopAppsInstalled() throws {
        let home = try scratch(), local = home.appendingPathComponent("AppData/Local"), roaming = home.appendingPathComponent("AppData/Roaming")
        func put(_ path: String, in folder: URL, age: TimeInterval = 0) throws {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.deletingLastPathComponent().path)
        }
        let store = "Claude-Data/claude_pzs8sxrjxfjjc/claude-code"
        for path in ["2.1.78/aaa/claude.exe", "2.1.355/0stale/claude.exe", "2.1.355/9new/claude.exe", "2.1.355/9new/.verified",
                     "2.1.355/not-a-hash/claude.exe", "malicious/aaa/claude.exe"] { try put("\(store)/\(path)", in: local) }
        try put("Claude/claude-code/2.1.9/claude.exe", in: roaming)
        try put("OpenAI/Codex/bin/ffff/codex.exe", in: local, age: 900)
        try put("OpenAI/Codex/bin/0000/codex.exe", in: local, age: 10)
        try put("Microsoft/WinGet/Packages/Google.AntigravityCLI_Source/agy.exe", in: local)
        try put("Microsoft/WinGet/Packages/Other.Tool/agy.exe", in: local)
        let environment = ["LocalAppData": local.path, "AppData": roaming.path, "Path": "C:\\tools;relative;;.;\\rooted;D:/bin/"]
        func found(_ agent: Executor, _ configured: String = "") throws -> [String] {
            try WindowsCLIPlatform(environment: environment).candidates(for: agent, configured: configured, environment: environment, home: home.path)
                .map { $0.replacingOccurrences(of: "\\", with: "/").replacingOccurrences(of: home.path + "/", with: "") }
        }
        #if os(Windows)
        XCTAssertEqual(try found(.claude), ["9new", "0stale"].map { "AppData/Local/\(store)/2.1.355/\($0)/claude.exe" }
            + ["AppData/Local/\(store)/2.1.355/claude.exe", "AppData/Local/\(store)/2.1.355/claude/claude.exe",
               "AppData/Local/\(store)/2.1.78/aaa/claude.exe", "AppData/Local/\(store)/2.1.78/claude.exe",
               "AppData/Local/\(store)/2.1.78/claude/claude.exe", "AppData/Roaming/Claude/claude-code/2.1.9/claude.exe",
               "AppData/Roaming/Claude/claude-code/2.1.9/claude/claude.exe", ".local/bin/claude.exe", "C:/tools/claude.exe", "D:/bin/claude.exe"])
        XCTAssertEqual(try found(.codex), ["AppData/Local/OpenAI/Codex/bin/0000/codex.exe", "AppData/Local/OpenAI/Codex/bin/ffff/codex.exe",
                                           "AppData/Local/Programs/OpenAI/Codex/bin/codex.exe", "C:/tools/codex.exe", "D:/bin/codex.exe"])
        XCTAssertEqual(try found(.antigravity).first, "AppData/Local/Microsoft/WinGet/Packages/Google.AntigravityCLI_Source/agy.exe")
        XCTAssertFalse(try found(.antigravity).contains { $0.contains("Other.Tool") })
        XCTAssertEqual(try found(.claude, "~\\tools\\claude.exe"), ["tools/claude.exe"])
        #else
        // The made-up account has no drive here, so only PATH remains.
        XCTAssertEqual(try found(.codex), ["C:/tools/codex.exe", "D:/bin/codex.exe"])
        #endif
        XCTAssertEqual(try found(.deepseek), ["C:/tools/dsh.exe", "D:/bin/dsh.exe"])
        XCTAssertEqual(try found(.zcode), [])
        XCTAssertEqual(try found(.claude, "E:\\my tools\\claude.exe"), ["E:/my tools/claude.exe"])
        XCTAssertEqual(try found(.claude, "claude.exe"), [], "A relative path would search the work folder.")
        XCTAssertThrowsError(try found(.codex, "C:\\npm\\codex.cmd")) { XCTAssertEqual($0 as? CLIPlatformError, .scriptLauncher("C:\\npm\\codex.cmd")) }
    }

    func testWindowsChildrenGetTheirSystemVariablesAndNothingElse() {
        #if os(Windows)
        let tool = URL(fileURLWithPath: "C:/fixture/claude.exe")
        let source = ["SystemRoot": "C:\\Windows", "windir": "C:\\Windows", "Temp": "C:\\T", "AppData": "C:\\A", "UserProfile": "C:\\Users\\me",
                      "ANTHROPIC_API_KEY": "synthetic", "NODE_OPTIONS": "--inspect", "Path": "C:\\discovery", "SSH_AUTH_SOCK": "x", "LANG": ""]
        let env = PrivacyGuard.cliEnvironment(from: source, executable: tool, home: "C:/Users/other")
        XCTAssertEqual(env["SYSTEMROOT"], "C:\\Windows")
        XCTAssertEqual([env["TEMP"], env["APPDATA"], env["USERPROFILE"]], ["C:\\T", "C:\\A", "C:\\Users\\me"])
        for name in ["ANTHROPIC_API_KEY", "NODE_OPTIONS", "SSH_AUTH_SOCK", "LANG", "Path"] { XCTAssertNil(env[name], name) }
        XCTAssertFalse(env["PATH"]!.contains("discovery"))
        XCTAssertEqual(PrivacyGuard.cliEnvironment(from: ["USERPROFILE": "relative"], executable: tool, home: "C:/Users/other")["USERPROFILE"], "C:\\Users\\other")
        #endif
    }

    /// The batch file must run that one program, whatever is in its path.
    func testWindowsLoginFileRunsOnlyTheChosenProgram() throws {
        let platform = WindowsCLIPlatform(environment: [:])
        let odd = URL(fileURLWithPath: "C:/it's 100% & (mine)/claude.exe")
        let file = try platform.login(agent: .claude, executable: odd, language: .zhTW)
        XCTAssertEqual(file.name, "claude-login.cmd")
        // Mac and Linux take the path for a relative one and put the current folder before it.
        let written = odd.path.replacingOccurrences(of: "/", with: "\\").replacingOccurrences(of: "%", with: "%%")
        XCTAssertTrue(written.hasSuffix("C:\\it's 100%% & (mine)\\claude.exe"), written)
        XCTAssertTrue(file.contents.contains("\"\(written)\" auth login\r\n"), file.contents)
        XCTAssertFalse(file.contents.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        let lines = file.contents.components(separatedBy: "\r\n")
        XCTAssertLessThan(try XCTUnwrap(lines.firstIndex(of: "set DISABLE_AUTOUPDATER=1")), try XCTUnwrap(lines.firstIndex { $0.hasSuffix(" auth login") }))
        #if os(Windows)
        let root = try scratch(), folder = root.appendingPathComponent("it's 100% & (mine)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = root.appendingPathComponent("log.txt")
        for (agent, arguments) in [(Executor.claude, "auth login"), (.codex, "login"), (.antigravity, "")] {
            let tool = try TestProgram.install("#!/bin/sh\nprintf '%s|%s\\n' \"$DISABLE_AUTOUPDATER\" \"$*\" >> '\(log.path)'\n",
                                               at: folder.appendingPathComponent(agent.executableName))
            let script = try LoginScript.write(agent: agent, executable: tool, in: root.appendingPathComponent("login"))
            // Do not let a missed termination notification block the rest of XCTest.
            // The batch file's final pause reads from NUL. Check the tool's actual
            // argument log below, independently of the status returned by pause.
            let window = ChildProcess(executable: URL(fileURLWithPath: "C:/Windows/System32/cmd.exe"),
                                      arguments: ["/d", "/c", script.path.replacingOccurrences(of: "/", with: "\\")])
            _ = try XCTUnwrap(window.runReadingOutput(timeout: 15) { _ in }, "Login script timed out for \(agent)")
            XCTAssertEqual(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").last.map(String.init), "1|" + arguments)
        }
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").count, 3)
        #endif
    }

    /// Codex on Windows falls back to read-only without an error when its sandbox is off.
    func testCodexMustReportTheSandboxThatWasAskedFor() {
        func failure(_ access: ExecutionAccess, _ reported: String?, windows: Bool = true) -> String? {
            var wire = CodexServerWire(access: access, rules: windows ? .windows : .posix)
            wire.receive(#"{"id":1,"result":{}}"#)
            wire.receive(#"{"id":2,"result":{"thread":{"id":"t"}\#(reported.map { #","sandbox":{"type":"\#($0)"}"# } ?? "")}}"#)
            XCTAssertEqual(wire.threadID == nil, wire.failure != nil)
            return wire.failure
        }
        XCTAssertNil(failure(.readOnly, "readOnly"))
        XCTAssertNil(failure(.stagedWrite, "workspaceWrite"))
        for (access, reported) in [(ExecutionAccess.stagedWrite, "readOnly"), (.inPlace, nil), (.readOnly, nil),
                                   (.readOnly, "workspaceWrite"), (.stagedWrite, "dangerFullAccess")] {
            XCTAssertEqual(failure(access, reported), RuntimeNote.codexSandboxMissing.text())
            XCTAssertNil(failure(access, reported, windows: false), "Mac and Linux are unchanged.")
        }
    }

    func testEmptyOrRelativeHomeIsNotPassedToAChild() {
        let tool = URL(fileURLWithPath: "/fixture/bin/codex")
        let fallback = FileManager.default.temporaryDirectory.appendingPathComponent("fallback")
        for value in ["", "relative", "../other", "~/override", "  "] {
            let source = ["HOME": value, "CODEX_HOME": "/elsewhere"]
            let child = PrivacyGuard.cliEnvironment(from: source, executable: tool, home: fallback.path)
            XCTAssertEqual(child["HOME"], fallback.path)
            XCTAssertEqual(CLIHost.homeDirectory(in: source, fallback: fallback), fallback)
            XCTAssertNil(child["CODEX_HOME"])
        }
    }

    func testChildPathDoesNotInheritDiscoveryPathOrUnrelatedVariables() {
        let tool = URL(fileURLWithPath: "/fixture/bin/claude")
        let source = ["PATH": "/custom/discovery", "AIROOM_FIXTURE": "not-for-child", "LANG": "en_US.UTF-8"]
        let env = PrivacyGuard.cliEnvironment(from: source, executable: tool, home: "/fixture/home")
        XCTAssertNil(env["AIROOM_FIXTURE"])
        XCTAssertEqual(env["LANG"], source["LANG"])
        XCTAssertEqual(env["HOME"], "/fixture/home")
        XCTAssertEqual(env["DISABLE_AUTOUPDATER"], "1")
        #if os(macOS)
        XCTAssertEqual(env["PATH"], "/fixture/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/opt/local/bin")
        #elseif os(Linux)
        XCTAssertEqual(env["PATH"], "/fixture/bin:/usr/local/bin:/usr/bin:/bin")
        #elseif os(Windows)
        let system = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "SYSTEMROOT" }?.value ?? "C:\\Windows"
        let folders = ["\\System32", "", "\\System32\\Wbem", "\\System32\\WindowsPowerShell\\v1.0"].map { system + $0 }
        XCTAssertEqual(env["PATH"], ([tool.deletingLastPathComponent().path] + folders).joined(separator: ";"))
        XCTAssertEqual(env["NODEFAULTCURRENTDIRECTORYINEXEPATH"], "1")
        #endif
    }

    #if os(Linux)
    func testLinuxHostIgnoresMacBundlesAndUsesItsNativeHomeAndLoginPolicy() throws {
        let root = try scratch()
        let mac = root.appendingPathComponent("Library/Application Support/Claude/claude-code/2.1.9/claude")
        let native = root.appendingPathComponent("bin/claude")
        try executable(mac)
        try executable(native)
        let env = ["PATH": native.deletingLastPathComponent().path, "HOME": root.path]
        XCTAssertEqual(try CommandPlan.resolveExecutable(agent: .claude, settings: NativeSettings(),
                                                        environment: env, home: root.path), native.resolvingSymlinksInPath())
        XCTAssertEqual(CLIHost.homeDirectory(in: env, fallback: mac).standardizedFileURL, root.standardizedFileURL)
        XCTAssertEqual(CLIHost.homeDirectory(in: ["HOME": "relative"], fallback: root), root)
        XCTAssertTrue(ZCode.nodeCandidates(home: root.path).contains("/usr/bin/node"))
        XCTAssertFalse(CommandPlan.fallbackPATH.contains("/opt/homebrew/bin"))
        for agent in [Executor.deepseek, .zcode] {
            XCTAssertThrowsError(try LoginScript.contents(agent: agent, executable: native)) {
                XCTAssertEqual($0 as? CLIPlatformError, .unsupportedLogin("Linux", agent))
            }
        }
    }
    #endif

    #if os(Windows)
    func testWindowsHostRefusesCLIBeforeLaunchOrWritingLoginFile() throws {
        let root = try scratch()
        // The three supported programs start; what stands in front of one does not.
        for name in ["codex.cmd", "codex.bat", "codex.PS1"] {
            let cli = root.appendingPathComponent(name)
            try Data("@echo must not run\r\n".utf8).write(to: cli)
            let settings = NativeSettings(codexPath: cli.path)
            XCTAssertThrowsError(try CommandPlan.resolveExecutable(agent: .codex, settings: settings)) {
                XCTAssertEqual($0 as? CLIPlatformError, .scriptLauncher(cli.path))
            }
            XCTAssertEqual(OfficialCLIProbe.check(agent: .codex, settings: settings), .unsupportedPlatform)
        }
        for path in ["codex.exe", "C:codex.exe", "\\tools\\codex.exe"] {
            XCTAssertThrowsError(try CommandPlan.resolveExecutable(agent: .codex, settings: NativeSettings(codexPath: path)), path)
        }
        let folder = root.appendingPathComponent("login")
        for agent in [Executor.deepseek, .zcode] {
            XCTAssertThrowsError(try LoginScript.write(agent: agent, executable: root.appendingPathComponent("x.exe"), in: folder)) {
                XCTAssertEqual($0 as? CLIPlatformError, .unsupportedLogin("Windows", agent))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let fallback = root.appendingPathComponent("other", isDirectory: true)
        XCTAssertEqual(CLIHost.homeDirectory(in: ["USERPROFILE": root.path], fallback: fallback).standardizedFileURL,
                       root.standardizedFileURL)
    }
    #endif

    #if os(macOS) || os(Linux)
    private func executable(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nprintf '%s|%s' \"$DISABLE_AUTOUPDATER\" \"$*\"\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    func testNativeLoginScriptRunsOnlyTheFixtureWithExpectedArguments() throws {
        let root = try scratch()
        let tool = root.appendingPathComponent("reader's tool")
        try executable(tool)
        for (agent, args) in [(Executor.claude, "auth login"), (.codex, "login"), (.antigravity, "")] {
            let script = try LoginScript.write(agent: agent, executable: tool, in: root.appendingPathComponent("private"))
            let text = try String(contentsOf: script, encoding: .utf8)
            #if os(macOS)
            XCTAssertTrue(text.hasPrefix("#!/bin/zsh\n"))
            XCTAssertEqual(script.pathExtension, "command")
            #else
            XCTAssertTrue(text.hasPrefix("#!/bin/sh\n"))
            XCTAssertEqual(script.pathExtension, "sh")
            #endif
            let process = Process()
            let output = Pipe()
            process.executableURL = script
            process.standardOutput = output
            process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin"]
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
            XCTAssertEqual(lines.filter { $0.hasPrefix("1|") }.map(String.init), ["1|" + args])
        }
    }

    func testLookupHonorsTheFirstExecutableAndNeverFallsBackFromAConfiguredPath() throws {
        let root = try scratch()
        let first = root.appendingPathComponent("a/agy")
        let second = root.appendingPathComponent("b/agy")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("directory/agy"), withIntermediateDirectories: true)
        try executable(first)
        try executable(second)
        let env = ["PATH": "\(root.path)/directory:\(root.path)/a:\(root.path)/b"]
        func lookup(_ path: String) throws -> URL {
            try CommandPlan.resolveExecutable(agent: .antigravity, settings: NativeSettings(antigravityPath: path),
                                              environment: env, home: root.path)
        }
        XCTAssertEqual(try lookup(""), first.resolvingSymlinksInPath())
        XCTAssertEqual(try lookup("  \(second.path)  "), second.resolvingSymlinksInPath())
        XCTAssertThrowsError(try lookup(root.appendingPathComponent("missing").path))
        #if os(Linux)
        XCTAssertEqual(try lookup("~/b/agy"), second.resolvingSymlinksInPath())
        #endif
    }
    #endif
}
