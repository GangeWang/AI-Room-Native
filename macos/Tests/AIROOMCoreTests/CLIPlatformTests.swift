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
        XCTAssertEqual(env["PATH"], tool.deletingLastPathComponent().path)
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
        let cli = root.appendingPathComponent("codex.exe")
        try Data("not a program".utf8).write(to: cli)
        let settings = NativeSettings(codexPath: cli.path)
        XCTAssertThrowsError(try CommandPlan.resolveExecutable(agent: .codex, settings: settings)) {
            XCTAssertEqual($0 as? CLIPlatformError, .unsupportedDiscovery("Windows"))
        }
        XCTAssertEqual(OfficialCLIProbe.check(agent: .codex, settings: settings), .unsupportedPlatform)
        XCTAssertThrowsError(try LoginScript.contents(agent: .codex, executable: cli)) {
            XCTAssertEqual($0 as? CLIPlatformError, .unsupportedLogin("Windows", .codex))
        }
        XCTAssertTrue(CommandPlan.fallbackPATH.isEmpty)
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
