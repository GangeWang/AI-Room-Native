import AIROOMCore
import Foundation

/// Puts the workstation together with what Windows has so far. The stage, OBS
/// and PDF pages are not there yet and say so instead of pretending.
@MainActor
enum WindowsWorkstation {
    static func make(store: LocalStateStore, outlets: WorkstationOutlets) -> WorkstationHost {
        let runner = CLIProcessRunner(executors: CLIExecutors(pdfRenderer: NoPDFPages(), inspector: NoAttachmentInspection()))
        var services = WorkstationServices(stage: { NoStage() }, broadcast: NoBroadcast())
        // Only names the pipe. The default is a caches folder, which on Windows is the temporary one.
        services.commandRooms.socketFolder = store.root.appendingPathComponent("command-rooms", isDirectory: true)
        return WorkstationHost(store: store, runner: runner, services: services, outlets: outlets)
    }
}

private struct NoPDFPages: PDFPageRendering {
    func render(_ data: Data, pageLimit: Int, check: () throws -> Void, receive: (Int, String, Data) throws -> Void) throws {
        throw CocoaError(.featureUnsupported)
    }
}

/// Only ZCode asks for this.
private struct NoAttachmentInspection: AttachmentInspecting {
    func pdfState(_ data: Data) -> PDFDocumentState { .unreadable }
    func imageState(_ data: Data) -> AttachedImageState { .unreadable }
}

@MainActor private final class NoStage: LiveStagePerforming {
    func drivesRig(_ agent: MemberID) -> Bool { false }
    func handOver(_ agent: MemberID) {}
    func takeBack(_ agent: MemberID) {}
    func stop() {}
    func perform(_ events: [LiveEvent], stage: LiveStageSettings, language: InterfaceLanguage) async {}
    func resetAvatars() async {}
}

@MainActor private final class NoBroadcast: LiveBroadcasting {
    let showInProgress = false
    func showStarted(_ settings: OBSSettings, topic: String) {}
    func showEnded() {}
    func caption(speaker: String, line: String) async {}
    func note(_ who: String, _ text: String) async {}
}
