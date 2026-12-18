import Foundation
import AIROOMCore
import AIROOMProcesses
import AIROOMSpeech
import AIROOMStage
import AIROOMTransport

public typealias SpeechPlayer = AIROOMSpeech.SpeechPlayer

extension VTubeStudioLauncher {
    public static let bundleIdentifier = "com.Denchi.VTube-Studio"

    public init() {
        self.init(locate: { Self.installedApp() }, isListening: { Self.portIsOpen($0) },
                  launch: Self.openNewInstance)
    }

    /// The native (non-Steam) build, checked by bundle id.
    public static func installedApp(candidates: [URL] = [
        URL(fileURLWithPath: "/Applications/VTubeStudio.app"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/VTubeStudio.app"),
    ]) -> URL? {
        candidates.first { Bundle(url: $0)?.bundleIdentifier == bundleIdentifier }
    }

    /// `open -n` starts a separate instance; `--nosteam` skips Steam.
    @Sendable public static func openNewInstance(_ app: URL) throws {
        let process = ChildProcess(executable: URL(fileURLWithPath: "/usr/bin/open"),
                                   arguments: ["-n", app.path, "--args", "--nosteam"], inheritInput: true)
        let errors = process.errors()
        do { try process.run() } catch { throw Failure.launchFailed(error.localizedDescription) }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: errors.readDataToEndOfFile(), as: UTF8.self)
            throw Failure.launchFailed(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public static func portIsOpen(_ port: Int) -> Bool { Loopback.portIsOpen(port) }
}

extension LiveStageDirector {
    public convenience init(speech: (any SpeechPlaying)? = nil) {
        self.init(speech: speech ?? SpeechPlayer(), launcher: VTubeStudioLauncher(),
                  makeClient: { VTubeStudioClient() })
    }
}

extension VTubeStudioClient {
    public init() { self.init(makeTransport: { WebSocketVTSTransport(port: $0) }) }
}

extension OBSClient {
    public init() {
        self.init(makeTransport: { WebSocketVTSTransport(port: $0) })
    }
}

extension OBSShowDirector {
    public convenience init(writeBackground: @escaping (Int, Int) throws -> String) {
        self.init(client: OBSClient(), writeBackground: writeBackground)
    }
}
