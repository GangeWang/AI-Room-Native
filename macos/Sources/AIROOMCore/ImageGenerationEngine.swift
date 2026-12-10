import Foundation

/// Everything lounge pictures use from outside, passed in so tests can use stand-ins.
public struct ImageGenerationServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    public var roomRunning: @MainActor () -> Bool
    public var setRoomRunning: @MainActor (Bool) -> Void
    public var liveActive: @MainActor () -> Bool
    /// A line for the status bar.
    public var report: @MainActor (String) -> Void
    /// Something the owner should see now: a title and a line.
    public var notify: @MainActor (String, String) -> Void

    public init(runner: any CLITaskRunning, workspace: URL, roomRunning: @escaping @MainActor () -> Bool,
                setRoomRunning: @escaping @MainActor (Bool) -> Void, liveActive: @escaping @MainActor () -> Bool,
                report: @escaping @MainActor (String) -> Void = { _ in },
                notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.runner = runner
        self.workspace = workspace
        self.roomRunning = roomRunning
        self.setRoomRunning = setRoomRunning
        self.liveActive = liveActive
        self.report = report
        self.notify = notify
    }
}

/// Pictures in the lounge: a member who runs on Codex draws one, optionally from reference pictures.
@MainActor
public final class ImageGenerationEngine {
    private let state: any SavedStateHolding
    private let services: ImageGenerationServices
    private var pending: (id: UUID, room: UUID, entry: UUID)?
    private var cancelled = false

    public init(state: any SavedStateHolding, services: ImageGenerationServices) {
        self.state = state
        self.services = services
    }

    private var archive: SavedState {
        get { state.archive }
        set { state.archive = newValue }
    }
    private func t(_ key: String) -> String { LocalizedUI.text(key, language: archive.settings.language) }
    private func persist() { state.persist() }

    /// The first enabled Codex member in room order, while the lounge is idle.
    public func availableMember(in room: TeamRoom?) -> MemberCard? {
        guard state.storageAvailable, !services.roomRunning(), !services.liveActive(),
              let room, room.isLounge else { return nil }
        let members = archive.members.filter { $0.enabled && $0.executor == .codex }
        for participant in room.participants {
            if let member = members.first(where: { $0.agent == participant }) { return member }
        }
        return nil
    }

    public func stop() {
        guard let pending else { return }
        let firstStop = !cancelled
        cancelled = true
        _ = services.runner.cancel(id: pending.id)
        guard firstStop else { return }
        archive.finishRoomReply(roomID: pending.room, entryID: pending.entry,
                                     text: t("已停止，這則回覆沒有轉交。"), delivery: .interrupted)
        persist()
    }

    /// Stores a picked picture's bytes (nil when unreadable) as a reference for an image request
    /// (PNG, JPG or WebP, up to 5 MB).
    public func storeReference(_ data: Data?, fileName: String) -> RoomImage? {
        guard let persistence = state.persistence else { return nil }
        guard let data, data.count <= 5 * 1_048_576 else {
            services.report(t("參考圖片需在 5 MB 以內。")); return nil
        }
        guard let type = GeneratedImages.imageType(data) else {
            services.report(t("參考圖片只支援 PNG、JPG 或 WebP。")); return nil
        }
        let attachment = ChatAttachment(fileName: fileName, kind: .image, mediaType: type.mediaType, byteCount: data.count)
        do { try persistence.storeAttachment(data, id: attachment.id) }
        catch { services.report(error.localizedDescription); return nil }
        return RoomImage(attachment: attachment)
    }

    public func imageData(_ image: RoomImage) -> Data? { try? state.persistence?.loadAttachment(id: image.attachment.id) }

    /// Asks a member who runs on Codex for one picture. A failed or stopped request is never re-sent.
    public func generateImage(request: String, references: [RoomImage], in room: TeamRoom?,
                       onStart: () -> Void) {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, request.count <= 4_000,
              let room, let member = availableMember(in: room),
              let index = archive.rooms.firstIndex(where: { $0.id == room.id }) else { return }
        do { try PrivacyGuard.validatePrompt(request) }
        catch { services.report(error.localizedDescription); return }
        let roomID = archive.rooms[index].id, entryID = UUID(), runID = UUID()
        archive.rooms[index].entries.append(RoomEntry(speaker: .user, displayName: t("你"), body: request,
                                                      isImageRequest: true, images: references))
        archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: member.agent, displayName: member.name,
                                                      body: t("正在畫圖……"), delivery: .inProgress, isImageRequest: true))
        archive.rooms[index].updatedAt = .now
        if archive.rooms[index].entries.count == 2 { archive.rooms[index].title = TopicNaming.title(from: request) }
        onStart()
        services.setRoomRunning(true)
        cancelled = false
        pending = (runID, roomID, entryID)
        persist()
        let prompt = GeneratedImages.prompt(request: request, member: member, team: archive.members,
                                            ownerName: archive.settings.ownerName, references: references.count)
        let settings = archive.settings
        Task {
            defer {
                pending = nil
                services.setRoomRunning(false)
                persist()
            }
            var scratch: URL?
            defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
            do {
                let prepared = try AttachmentPreparation.prepare(references.map(\.attachment), from: state.persistence)
                scratch = prepared.scratch
                let result = try await services.runner.runDetailed(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                    fallbackWorkspace: services.workspace, access: .readOnly,
                    options: CLIRunOptions(attachments: prepared.files, imageGeneration: true), onUpdate: { _ in })
                guard !cancelled else { return } // Stop already settled the bubble.
                let images = try saveGeneratedImages(result.images)
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                archive.finishRoomReply(roomID: roomID, entryID: entryID,
                                             text: text.isEmpty ? t("畫好了。") : String(text.prefix(4_000)), delivery: .completed)
                if let room = archive.rooms.firstIndex(where: { $0.id == roomID }),
                   let entry = archive.rooms[room].entries.firstIndex(where: { $0.id == entryID }) {
                    archive.rooms[room].entries[entry].images = images
                    // Codex's continued room conversation never sees its own lines; start it afresh.
                    archive.rooms[room].sessions[member.agent.rawValue] = nil
                }
                services.notify(t("\(member.name) 畫好了"), text)
            } catch {
                guard !cancelled else { return }
                archive.finishRoomReply(roomID: roomID, entryID: entryID,
                                             text: t("圖片沒有完成，沒有自動重送：") + error.localizedDescription, delivery: .failed)
            }
        }
    }

    private func saveGeneratedImages(_ payloads: [GeneratedImagePayload]) throws -> [RoomImage] {
        guard let persistence = state.persistence else { throw StateProtectionError.encryptionUnavailable }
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
