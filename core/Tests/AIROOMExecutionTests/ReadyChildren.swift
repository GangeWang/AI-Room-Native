import Foundation
@testable import AIROOMProcesses

/// Children that say `ready` once they have started. How long a program takes to start is up to the computer, so a
/// test that is about what happens afterwards waits for that word first. All its children share one limit, which is
/// only for a child that never gets there.
enum ReadyChildren {
    enum Failure: Error { case silent(String), unexpected(String), ended(String) }
    static let word = "ready"

    /// Runs `body` while every child is ready. All of them have ended when this returns or throws.
    static func run(_ children: [ChildProcess], within limit: Duration = .seconds(60), _ body: () throws -> Void) throws {
        let deadline = ContinuousClock.now + limit
        var started: [(child: ChildProcess, output: FileHandle)] = []
        defer { for (child, _) in started { end(child) } }
        for child in children {
            let output = child.output()
            try child.run()
            started.append((child, output))
        }
        for (child, output) in started { try wait(for: child, output: output, until: deadline) }
        // The first ones may have left while the others were starting.
        for (child, _) in started where !child.isRunning { throw Failure.ended(word) }
        try body()
    }

    /// Looks without blocking: a child that hangs keeps its pipe open and says nothing.
    static func wait(for child: ChildProcess, output: FileHandle, until deadline: ContinuousClock.Instant) throws {
        var stream = ProcessOutput(stdout: output), said = Data()
        let word = Data(word.utf8)
        func heard() -> String { String(decoding: said, as: UTF8.self) }
        while said != word {
            guard ContinuousClock.now < deadline else { throw Failure.silent(heard()) }
            guard let part = try stream.next(milliseconds: 20)?.output else { continue }
            guard !part.isEmpty else { throw Failure.ended(heard()) }
            said.append(part)
            guard word.starts(with: said) else { throw Failure.unexpected(heard()) }
        }
        guard child.isRunning else { throw Failure.ended(heard()) }
    }

    private static func end(_ child: ChildProcess) {
        #if os(Windows)
        child.endJob()
        child.waitUntilExit()
        #else
        child.stopAndWait()
        #endif
    }
}
