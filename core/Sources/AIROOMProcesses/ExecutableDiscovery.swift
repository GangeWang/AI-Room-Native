import Foundation

/// Host installation layout and executable checks, independent of model settings.
package enum ExecutableDiscovery {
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
        #if os(Windows)
        let name = name + ".exe"
        #endif
        guard let tool = executable?.deletingLastPathComponent().appendingPathComponent(name),
              isExecutable(tool) else { return nil }
        return tool
    }
}
