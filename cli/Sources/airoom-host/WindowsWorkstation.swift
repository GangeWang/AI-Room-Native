import AIROOMCore
import AIROOMHostKit
import AIROOMWindowsPDF
import AIROOMWindowsStage
import AIROOMWindowsSpeech
import Foundation

/// Compose one platform adapter for both performance and rehearsal.
@MainActor
final class WindowsWorkstation {
    private(set) var studio: HostStudio?

    func make(store: LocalStateStore, outlets: WorkstationOutlets) -> WorkstationHost {
        let runner = CLIProcessRunner(executors: CLIExecutors(pdfRenderer: WindowsPDFRenderer(), inspector: NoAttachmentInspection()))
        let platform = WindowsStudio(root: store.root)
        studio = HostStudio(stage: platform.stage, obs: platform.obs, hasBody: LiveBodyServices.bundledBody() != nil,
                            voices: { SpeechPlayer.voices().map { .init(id: $0.id, name: $0.name, language: $0.language) } },
                            speechProblem: { language in
            switch platform.speech.lastFailure {
            case .synthesis: language == .english ? "Could not synthesize speech. Choose another voice." : "無法合成語音，請改用其他聲音。"
            case .output: language == .english ? "Could not play speech. Check the audio device." : "語音播放失敗，請檢查音訊裝置。"
            case nil: nil
            }
        })
        var services = WorkstationServices(stage: { platform.stage }, broadcast: platform.obs)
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
