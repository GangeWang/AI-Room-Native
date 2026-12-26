import AIROOMCore
import AIROOMFiles
import AIROOMStage
import AIROOMTransport
import AIROOMWindowsSpeech
import AIROOMWindowsTransport
import CWindowsStudio
import Foundation
import WinSDK

/// Stage services shared by the show and rehearsal page. Construction does
/// not open a connection, start a program, or play sound.
@MainActor
package final class WindowsStudio {
    package let speech: SpeechPlayer
    package let stage: LiveStageDirector
    package let obs: OBSShowDirector

    package init(root: URL) {
        let speaker = SpeechPlayer()
        speech = speaker
        stage = LiveStageDirector(speech: speaker, launcher: WindowsVTubeStudio.launcher()) {
            VTubeStudioClient(makeTransport: { WebSocketVTSTransport(port: $0) })
        }
        let client = OBSClient(makeTransport: { WebSocketVTSTransport(port: $0) })
        obs = OBSShowDirector(client: client, applicationAudioID: nil, sceneInputs: Self.inputs) { width, height in
            try WindowsBackground.write(width: width, height: height, under: root)
        }
    }

    // Keep the owner's OBS mixer. Adding a desktop capture without consent can
    // capture unrelated programs or double the default Windows desktop audio.
    // GDI+ uses a single BGR color, unlike the FreeType gradient settings.
    static var inputs: OBSSceneInputs {
        var inputs = OBSSceneInputs(textKind: "text_gdiplus_v3") { text, size, _, outlined, color in
            ["text": .string(text),
             "font": .object(["face": .string("Microsoft JhengHei"), "style": .string("Regular"),
                              "size": .number(Double(size)), "flags": .number(0)]),
             "read_from_file": .bool(false), "extents": .bool(false),
             "outline": .bool(outlined), "outline_size": .number(2), "outline_color": .number(0),
             "color": .number(Double(color & 0x00FFFFFF)), "opacity": .number(100)]
        }
        inputs.ndiHostName = computerName
        inputs.checkOwnership = true
        return inputs
    }

    // Foundation can return "localhost" on Windows. Ask Windows for the
    // actual host label, without taking a network or environment override.
    private nonisolated static func computerName() throws -> String {
        var size: DWORD = 0
        _ = GetComputerNameExW(ComputerNameDnsHostname, nil, &size)
        guard size > 1 else { throw OBSError.localNDIHostUnavailable }
        var name = [WCHAR](repeating: 0, count: Int(size))
        guard GetComputerNameExW(ComputerNameDnsHostname, &name, &size), size > 0 else {
            throw OBSError.localNDIHostUnavailable
        }
        return String(decoding: name.prefix(Int(size)), as: UTF16.self)
    }
}

enum WindowsBackground {
    static func render(width: Int, height: Int) throws -> Data {
        guard let w = UInt32(exactly: width), let h = UInt32(exactly: height) else { throw CocoaError(.fileWriteUnknown) }
        var size = 0
        guard let bytes = ar_live_background(w, h, &size) else { throw CocoaError(.fileWriteUnknown) }
        defer { ar_free_background(bytes) }
        return Data(bytes: bytes, count: size)
    }

    static func write(width: Int, height: Int, under root: URL) throws -> String {
        let bytes = try render(width: width, height: height)
        let directory = root.appendingPathComponent("obs", isDirectory: true)
        let files = TransactionFiles()
        if try files.entry(at: directory) == nil { try files.createPrivateDirectory(directory) }
        let container = try WorkspaceRoot(directory)
        let name = "live-background-\(width)x\(height).png"
        var destination = directory.appendingPathComponent(name)
        return try withExtendedLifetime(container) {
            if let existing = try files.entry(at: destination) {
                guard existing.kind == .regular else { throw CocoaError(.fileWriteInvalidFileName) }
                if try WorkspaceRoot.readRegularFile(destination).data == bytes { return destination.path }
                // Keep an image somebody replaced or customized in the meantime.
                destination = directory.appendingPathComponent("live-background-\(UUID()).png")
            }
            try files.writeNew(bytes, to: destination)
            return destination.path
        }
    }
}
