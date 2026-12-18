import Foundation

/// Host installation layout and executable checks, independent of model settings.
package enum ExecutableDiscovery {
    package static let fallbackPATH = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/opt/local/bin"]

    /// The desktop product moved from Codex.app to ChatGPT.app, and newer
    /// macOS builds package the command inside CodexCLI.app. Prefer the vendor's
    /// launcher (which resolves its own resources) over the nested Mach-O.
    /// Do not scan arbitrary user directories or start the GUI application.
    /// DeepSeek Harness.app ships its CLI launcher (a shell script that runs the
    /// app's own Node runtime) inside the bundle.
    package static func bundledDeepSeekPaths(home: String = NSHomeDirectory()) -> [String] {
        ["/Applications/DeepSeek Harness.app", "\(home)/Applications/DeepSeek Harness.app"]
            .map { "\($0)/Contents/Resources/runtime/cli/bin/dsh" }
    }

    package static func bundledCodexPaths(home: String = NSHomeDirectory()) -> [String] {
        let apps = ["/Applications/ChatGPT.app", "\(home)/Applications/ChatGPT.app",
                    "/Applications/Codex.app", "\(home)/Applications/Codex.app"]
        return apps.flatMap { app in
            ["\(app)/Contents/Resources/codex-cli/bin/codex",
             "\(app)/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
             "\(app)/Contents/Resources/codex"]
        }
    }

    /// Claude Desktop installs an independent, versioned Claude Code executable
    /// after its Code tab has been used. The location is intentionally distinct
    /// from /Applications/Claude.app, which is the Electron GUI, not a CLI.
    /// Use the latest numeric version and re-resolve on each invocation, because
    /// the desktop updater can replace/remove a version directory.
    package static func bundledClaudePaths(home: String = NSHomeDirectory(),
                                           fileManager: FileManager = .default) -> [String] {
        let parent = (home as NSString).appendingPathComponent("Library/Application Support/Claude/claude-code")
        guard let entries = try? fileManager.contentsOfDirectory(atPath: parent) else { return [] }
        func version(_ name: String) -> [Int]? {
            let pieces = name.split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count >= 2, pieces.count <= 4,
                  pieces.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
            let nums = pieces.compactMap { Int($0) }
            return nums.count == pieces.count ? nums : nil
        }
        let ordered = entries.compactMap { name -> (String, [Int])? in
            guard let parsed = version(name) else { return nil }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: (parent as NSString).appendingPathComponent(name),
                                         isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return (name, parsed)
        }.sorted { a, b in
            for index in 0..<max(a.1.count, b.1.count) {
                let left = index < a.1.count ? a.1[index] : 0
                let right = index < b.1.count ? b.1[index] : 0
                if left != right { return left > right }
            }
            return a.0 > b.0
        }
        return ordered.flatMap { name, _ in
            let base = (parent as NSString).appendingPathComponent(name)
            // Newer desktop builds add a content-hash level:
            // <version>/<hash>/claude.app. Prefer hashes the updater marked `.verified`.
            let hashes = ((try? fileManager.contentsOfDirectory(atPath: base)) ?? []).filter { hash in
                var isDirectory: ObjCBool = false
                return !hash.isEmpty && hash.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
                    && fileManager.fileExists(atPath: (base as NSString).appendingPathComponent(hash),
                                              isDirectory: &isDirectory) && isDirectory.boolValue
            }.sorted { a, b in
                let verifiedA = fileManager.fileExists(atPath: "\(base)/\(a)/.verified")
                let verifiedB = fileManager.fileExists(atPath: "\(base)/\(b)/.verified")
                return verifiedA != verifiedB ? verifiedA : a < b
            }
            return hashes.map { "\(base)/\($0)/claude.app/Contents/MacOS/claude" }
                + ["\(base)/claude.app/Contents/MacOS/claude", "\(base)/claude"]
        }
    }

    package static func installedNodeVersion(_ node: URL) -> String? {
        let process = ChildProcess(executable: node, arguments: ["--version"], environment: ["PATH": "/usr/bin:/bin"])
        let output = process.output()
        guard (try? process.run()) != nil else { return nil }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
        let data = output.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return process.terminationStatus == 0 ? String(decoding: data.prefix(64), as: UTF8.self) : nil
    }

    package static func firstExecutable(_ candidates: [String]) throws -> URL? {
        for candidate in candidates {
            let expanded = (candidate as NSString).expandingTildeInPath
            let absolute = URL(fileURLWithPath: expanded).standardizedFileURL
            if FileManager.default.isExecutableFile(atPath: absolute.path) &&
                !((try? absolute.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? true) {
                let resolved = absolute.resolvingSymlinksInPath()
                try ArchitectureGuard.verifyDirectExecutable(resolved)
                return resolved
            }
        }
        return nil
    }

    package static func zcodePaths(home: String = NSHomeDirectory()) -> [String] {
        ["/Applications/ZCode.app/Contents/MacOS/ZCode", "\(home)/Applications/ZCode.app/Contents/MacOS/ZCode"]
    }

    package static func nodePaths(home: String = NSHomeDirectory()) -> [String] {
        ["/opt/homebrew/bin/node", "/usr/local/bin/node", "\(home)/.volta/bin/node", "\(home)/.local/bin/node"]
    }

    package static func zcodeVersion(for executable: URL) -> String {
        let plist = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        let info = (try? Data(contentsOf: plist)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
        return info?["CFBundleShortVersionString"] as? String ?? "3.17.2"
    }

    package static func firstNode(_ paths: [String], acceptable: (URL) -> Bool) -> URL? {
        for path in paths where FileManager.default.isExecutableFile(atPath: path) {
            let node = URL(fileURLWithPath: path)
            if acceptable(node) { return node }
        }
        return nil
    }

    package static func isExecutable(_ url: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: url.path)
    }

    package static func companion(named name: String, beside executable: URL? = Bundle.main.executableURL) -> URL? {
        guard let tool = executable?.deletingLastPathComponent().appendingPathComponent(name),
              isExecutable(tool) else { return nil }
        return tool
    }
}
