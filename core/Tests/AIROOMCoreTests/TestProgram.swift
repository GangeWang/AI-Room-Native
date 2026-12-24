import Foundation
import XCTest

/// A shell script that the code under test can start like an installed program.
enum TestProgram {
    /// Writes the script and returns the program to start.
    @discardableResult
    static func install(_ script: String, at url: URL) throws -> URL {
        try Data(script.utf8).write(to: url)
        return try startable(url)
    }

    /// Makes the script at `url` startable and returns the program to start.
    /// Windows starts only real programs, so there a small launcher beside the
    /// script runs it with the shell that comes with Git.
    static func startable(_ url: URL) throws -> URL {
        #if os(Windows)
        guard FileManager.default.fileExists(atPath: shell.path) else { throw XCTSkip("Git for Windows is needed to run the test's script.") }
        var script = try String(contentsOf: url, encoding: .utf8)
        for (name, program) in [("/bin/sh", shell), ("/usr/bin/python3 -I", python)] {
            script = script.replacingOccurrences(of: "#!\(name)\n", with: "#!\(program.path)\n")
        }
        try Data(script.utf8).write(to: url)
        let program = url.appendingPathExtension("exe")
        if FileManager.default.fileExists(atPath: program.path) { return program }
        let launcher = Bundle(for: Marker.self).bundleURL.appendingPathComponent("TestProgramLauncher.exe")
        try FileManager.default.copyItem(at: launcher, to: program)
        return program
        #else
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
        #endif
    }

    #if os(Windows)
    static let shell = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:/Program Files") + "/Git/usr/bin/sh.exe")
    /// The Store's empty stand-in for Python is a link and only opens the Store.
    private static let python: URL = {
        let folders = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value.split(separator: ";") ?? []
        return folders.filter { !$0.contains("WindowsApps") }.map { URL(fileURLWithPath: $0 + "/python.exe") }
            .first { FileManager.default.fileExists(atPath: $0.path) } ?? URL(fileURLWithPath: "C:/python-is-not-installed.exe")
    }()
    #else
    static let shell = URL(fileURLWithPath: "/bin/sh")
    #endif

    private final class Marker {}
}
