import Foundation
import XCTest

/// A shell script that the code under test can start like an installed program.
enum TestProgram {
    /// Writes the script and returns the program to start. Windows starts only
    /// real programs, so there a small launcher beside the script runs it with
    /// the shell that comes with Git.
    @discardableResult
    static func install(_ script: String, at url: URL) throws -> URL {
        #if os(Windows)
        let shell = (ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:/Program Files").replacingOccurrences(of: "\\", with: "/")
            + "/Git/usr/bin/sh.exe"
        guard FileManager.default.fileExists(atPath: shell) else { throw XCTSkip("Git for Windows is needed to run the test's script.") }
        try Data(script.replacingOccurrences(of: "#!/bin/sh\n", with: "#!\(shell)\n").utf8).write(to: url)
        let program = url.appendingPathExtension("exe")
        if FileManager.default.fileExists(atPath: program.path) { return program }
        let launcher = Bundle(for: Marker.self).bundleURL.appendingPathComponent("TestProgramLauncher.exe")
        try FileManager.default.copyItem(at: launcher, to: program)
        return program
        #else
        try Data(script.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
        #endif
    }

    private final class Marker {}
}
