import AIROOMCore
import AIROOMWindowsPDF
import Foundation

/// Puts the Windows workstation together. The live stage and OBS are separate adapters.
@MainActor
enum WindowsWorkstation {
    static func make(store: LocalStateStore, outlets: WorkstationOutlets) -> WorkstationHost {
        let runner = CLIProcessRunner(executors: CLIExecutors(pdfRenderer: WindowsPDFRenderer(), inspector: NoAttachmentInspection()))
        var services = WorkstationServices(stage: { NoStage() }, broadcast: NoBroadcast())
        // Only names the pipe. The default is a caches folder, which on Windows is the temporary one.
        services.commandRooms.socketFolder = store.root.appendingPathComponent("command-rooms", isDirectory: true)
        return WorkstationHost(store: store, runner: runner, services: services, outlets: outlets)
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
