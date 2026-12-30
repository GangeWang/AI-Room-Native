import Foundation

/// Host installation layout and executable checks, independent of model settings.
package enum ExecutableDiscovery {
    package static func installedNodeVersion(_ node: URL) -> String? {
        let process = ChildProcess(executable: node, arguments: ["--version"], environment: ["PATH": "/usr/bin:/bin"])
        let output = process.output()
        guard (try? process.run()) != nil else { return nil }
        let watchdog = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
        let data = output.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return process.terminationStatus == 0 ? String(decoding: data.prefix(64), as: UTF8.self) : nil
    }

    package static func firstExecutable(_ candidates: [String]) throws -> URL? {
        for candidate in candidates {
            let expanded = (candidate as NSString).expandingTildeInPath
            #if os(Windows)
            guard !candidate.utf16.contains(0) else { continue }
            let absolute = URL(fileURLWithPath: expanded, isDirectory: false).standardizedFileURL
            if absolute.path.utf16.count >= 260 {
                if isExecutable(absolute) { return absolute }
                continue
            }
            #else
            let absolute = URL(fileURLWithPath: expanded).standardizedFileURL
            #endif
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
        for path in paths {
            #if os(Windows)
            let node = URL(fileURLWithPath: path, isDirectory: false)
            guard isExecutable(node) else { continue }
            #else
            guard FileManager.default.isExecutableFile(atPath: path) else { continue }
            let node = URL(fileURLWithPath: path)
            #endif
            if acceptable(node) { return node }
        }
        return nil
    }

    package static func isExecutable(_ url: URL) -> Bool {
        #if os(Windows)
        WindowsExecutable.isExecutable(url)
        #else
        FileManager.default.isExecutableFile(atPath: url.path)
        #endif
    }

    package static func companion(named name: String) -> URL? {
        #if os(Windows)
        companion(named: name, beside: WindowsExecutable.image())
        #else
        companion(named: name, beside: Bundle.main.executableURL)
        #endif
    }

    package static func companion(named name: String, beside executable: URL?) -> URL? {
        #if os(Windows)
        let name = name + ".exe"
        #endif
        guard let tool = executable?.deletingLastPathComponent().appendingPathComponent(name),
              isExecutable(tool) else { return nil }
        return tool
    }
}
