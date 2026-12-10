import Foundation
import AIROOMCore

/// Lounge pictures: reads a picked reference file (with the sandbox's permission) and
/// hands the rest to the core's image generation.
@MainActor
final class LoungeImageGeneration {
    private let engine: ImageGenerationEngine

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, notify: @escaping @MainActor (String, String) -> Void) {
        engine = ImageGenerationEngine(state: archiveStore, services: ImageGenerationServices(
            runner: runner, workspace: workspace,
            roomRunning: { [unowned activity] in activity.roomRunning },
            setRoomRunning: { [unowned activity] in activity.roomRunning = $0 },
            liveActive: { [unowned activity] in activity.liveActive },
            report: { [unowned status] in status.message = $0 },
            notify: notify))
    }

    /// The first enabled Codex member in room order, while the lounge is idle.
    func availableMember(in room: TeamRoom?) -> MemberCard? { engine.availableMember(in: room) }
    func stop() { engine.stop() }

    /// Stores a picked picture as a reference for an image request (PNG, JPG or WebP, up to 5 MB).
    func storeImageReference(_ url: URL) -> RoomImage? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return engine.storeReference(try? Data(contentsOf: url), fileName: url.lastPathComponent)
    }

    func imageData(_ image: RoomImage) -> Data? { engine.imageData(image) }

    /// Asks a member who runs on Codex for one picture. A failed or stopped request is never re-sent.
    func generateImage(request: String, references: [RoomImage], in room: TeamRoom?, onStart: () -> Void) {
        engine.generateImage(request: request, references: references, in: room, onStart: onStart)
    }
}
