import Foundation
import AIROOMCore

@MainActor
final class LoungeImageGeneration {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    private let runner: any CLIRunning
    private let workspace: URL
    private let notify: @MainActor (String, String) -> Void
    private var pending: (id: UUID, room: UUID, entry: UUID)?
    private var cancelled = false

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.runner = runner
        self.workspace = workspace
        self.notify = notify
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
    private var persistence: LocalStateStore? { archiveStore.persistence }
    private var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }

    private func t(_ key: String) -> String { status.text(key, language: archive.settings.language) }
    private func persist() { archiveStore.persist() }

    /// The first enabled Codex member in room order, while the lounge is idle.
    func availableMember(in room: TeamRoom?) -> MemberCard? {
        guard archiveStore.storageAvailable, !activity.roomRunning, !activity.liveActive,
              let room, room.isLounge else { return nil }
        let members = archive.members.filter { $0.enabled && $0.executor == .codex }
        for participant in room.participants {
            if let member = members.first(where: { $0.agent == participant }) { return member }
        }
        return nil
    }

    func stop() {
        guard let pending else { return }
        let firstStop = !cancelled
        cancelled = true
        _ = runner.cancel(id: pending.id)
        guard firstStop else { return }
        archiveStore.finishRoomReply(roomID: pending.room, entryID: pending.entry,
                                     text: t("已停止，這則回覆沒有轉交。"), delivery: .interrupted)
        persist()
    }

    /// Stores a picked picture as a reference for an image request (PNG, JPG or WebP, up to 5 MB).
    func storeImageReference(_ url: URL) -> RoomImage? {
        guard let persistence else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count <= 5 * 1_048_576 else {
            statusMessage = t("參考圖片需在 5 MB 以內。"); return nil
        }
        guard let type = GeneratedImages.imageType(data) else {
            statusMessage = t("參考圖片只支援 PNG、JPG 或 WebP。"); return nil
        }
        let attachment = ChatAttachment(fileName: url.lastPathComponent, kind: .image, mediaType: type.mediaType, byteCount: data.count)
        do { try persistence.storeAttachment(data, id: attachment.id) }
        catch { statusMessage = error.localizedDescription; return nil }
        return RoomImage(attachment: attachment)
    }

    func imageData(_ image: RoomImage) -> Data? { try? persistence?.loadAttachment(id: image.attachment.id) }

    /// Asks a member who runs on Codex for one picture. A failed or stopped request is never re-sent.
    func generateImage(request: String, references: [RoomImage], in room: TeamRoom?,
                       onStart: () -> Void) {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, request.count <= 4_000,
              let room, let member = availableMember(in: room),
              let index = archive.rooms.firstIndex(where: { $0.id == room.id }) else { return }
        do { try PrivacyGuard.validatePrompt(request) }
        catch { statusMessage = error.localizedDescription; return }
        let roomID = archive.rooms[index].id, entryID = UUID(), runID = UUID()
        archive.rooms[index].entries.append(RoomEntry(speaker: .user, displayName: t("你"), body: request,
                                                      isImageRequest: true, images: references))
        archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: member.agent, displayName: member.name,
                                                      body: t("正在畫圖……"), delivery: .inProgress, isImageRequest: true))
        archive.rooms[index].updatedAt = .now
        if archive.rooms[index].entries.count == 2 { archive.rooms[index].title = TopicNaming.title(from: request) }
        onStart()
        activity.roomRunning = true
        cancelled = false
        pending = (runID, roomID, entryID)
        persist()
        let prompt = GeneratedImages.prompt(request: request, member: member, team: archive.members,
                                            ownerName: archive.settings.ownerName, references: references.count)
        let settings = archive.settings
        Task {
            defer {
                pending = nil
                activity.roomRunning = false
                persist()
            }
            var scratch: URL?
            defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
            do {
                let prepared = try AttachmentPreparation.prepare(references.map(\.attachment), from: persistence)
                scratch = prepared.scratch
                let result = try await runner.runDetailed(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                    fallbackWorkspace: workspace, access: .readOnly,
                    options: CLIRunOptions(attachments: prepared.files, imageGeneration: true), onUpdate: { _ in })
                guard !cancelled else { return } // Stop already settled the bubble.
                let images = try saveGeneratedImages(result.images)
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                archiveStore.finishRoomReply(roomID: roomID, entryID: entryID,
                                             text: text.isEmpty ? t("畫好了。") : String(text.prefix(4_000)), delivery: .completed)
                if let room = archive.rooms.firstIndex(where: { $0.id == roomID }),
                   let entry = archive.rooms[room].entries.firstIndex(where: { $0.id == entryID }) {
                    archive.rooms[room].entries[entry].images = images
                    // Codex's continued room conversation never sees its own lines; start it afresh.
                    archive.rooms[room].sessions[member.agent.rawValue] = nil
                }
                notify(t("\(member.name) 畫好了"), text)
            } catch {
                guard !cancelled else { return }
                archiveStore.finishRoomReply(roomID: roomID, entryID: entryID,
                                             text: t("圖片沒有完成，沒有自動重送：") + error.localizedDescription, delivery: .failed)
            }
        }
    }

    private func saveGeneratedImages(_ payloads: [GeneratedImagePayload]) throws -> [RoomImage] {
        guard let persistence else { throw StateProtectionError.encryptionUnavailable }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return try payloads.prefix(10).map { payload in
            let image = try GeneratedImages.bytes(of: payload, codexHome: home)
            let attachment = ChatAttachment(fileName: "AIROOM-圖片.\(image.fileExtension)", kind: .image,
                                            mediaType: image.mediaType, byteCount: image.data.count)
            try persistence.storeAttachment(image.data, id: attachment.id)
            return RoomImage(attachment: attachment, revisedPrompt: payload.revisedPrompt)
        }
    }
}
