import Foundation

/// Everything lounge pictures use from outside, passed in so tests can use stand-ins.
public struct ImageGenerationServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// A result for the host, separate from persisted text.
    public var report: @MainActor (RoomReport) -> Void
    /// A notification and its unmodified content.
    public var notify: @MainActor (RoomNotice, String) -> Void

    public init(runner: any CLITaskRunning, workspace: URL, activity: ActivityState,
                report: @escaping @MainActor (RoomReport) -> Void = { _ in },
                notify: @escaping @MainActor (RoomNotice, String) -> Void = { _, _ in }) {
        self.runner = runner
        self.workspace = workspace
        self.activity = activity
        self.report = report
        self.notify = notify
    }
}

/// A sheet owns the bytes of a new pick. Existing room pictures only carry their stored ID.
package struct LoungeImageReference: Identifiable, Sendable {
    package static let limit = 4
    fileprivate static let maxBytes = 5 * 1_048_576
    package let image: RoomImage
    package var id: UUID { image.id }
    package var preview: Data? { picked?.data }
    fileprivate let picked: PickedMaterial?

    package init(stored image: RoomImage) {
        self.image = image
        self.picked = nil
    }

    fileprivate init(_ material: PickedMaterial) {
        self.image = RoomImage(attachment: material.attachment)
        self.picked = material
    }
}

/// Pictures in the lounge: a member who runs on Codex draws one, optionally from reference pictures.
@MainActor
public final class ImageGenerationEngine: SavedStateBacked {
    let state: any SavedStateHolding
    private let services: ImageGenerationServices
    // The bubble may exist before the runner starts or after it accepts cancellation.
    private var pending: (id: UUID?, room: UUID, entry: UUID)?
    private var cancelled = false

    public init(state: any SavedStateHolding, services: ImageGenerationServices) {
        self.state = state
        self.services = services
    }

    /// The first enabled Codex member in room order, while the lounge is idle.
    public func availableMember(in room: TeamRoom?) -> MemberCard? {
        guard state.storageAvailable, !services.activity.roomRunning, !services.activity.liveActive,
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
        if let id = pending.id, services.runner.cancel(id: id) {
            self.pending?.id = nil
        }
        guard firstStop else { return }
        archive.finishRoomReply(roomID: pending.room, entryID: pending.entry,
                                     text: "已停止，這則回覆沒有轉交。", delivery: .interrupted)
        persist()
    }

    /// Reject a known oversized file without opening it. A failed read has no result.
    private enum ReferenceRead {
        case tooLarge
        case bytes(Data)
    }

    /// Immediate storage for callers that already own the reference. A picker uses pickReference instead.
    public func storeReference(_ data: Data?, fileName: String) -> RoomImage? {
        guard state.storageAvailable, let persistence = state.persistence,
              let material = referenceMaterial(data.map(ReferenceRead.bytes), fileName: fileName) else { return nil }
        do { try persistence.storeAttachment(material.data, id: material.attachment.id) }
        catch { services.report(.failure(error)); return nil }
        return RoomImage(attachment: material.attachment)
    }

    /// Reading a selection never creates a sealed file. A late picker must recheck permission.
    package func pickReference(_ url: URL, fileAccess: (any ScopedFileAccess)? = nil) -> LoungeImageReference? {
        guard state.storageAvailable, state.persistence != nil else { return nil }
        let access = fileAccess ?? PlatformDefaults.fileAccess
        let read: ReferenceRead? = try? access.withAccess(to: url) {
            // The picker may reuse a URL after the file was replaced.
            var current = url
            current.removeAllCachedResourceValues()
            let info = try current.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, let size = info.fileSize else { return nil }
            guard size <= LoungeImageReference.maxBytes else { return .tooLarge }
            let handle = try FileHandle(forReadingFrom: current)
            defer { try? handle.close() }
            return .bytes(try handle.read(upToCount: LoungeImageReference.maxBytes + 1) ?? Data())
        }
        guard state.storageAvailable, let material = referenceMaterial(read, fileName: url.lastPathComponent) else { return nil }
        return LoungeImageReference(material)
    }

    private func referenceMaterial(_ read: ReferenceRead?, fileName: String) -> PickedMaterial? {
        guard let read else {
            services.report(.rejected(.unreadableReference)); return nil
        }
        guard case let .bytes(data) = read, data.count <= LoungeImageReference.maxBytes else {
            services.report(.rejected(.oversizedReference(maxBytes: LoungeImageReference.maxBytes))); return nil
        }
        guard let type = GeneratedImages.imageType(data) else {
            services.report(.rejected(.unsupportedReference)); return nil
        }
        let attachment = ChatAttachment(fileName: fileName, kind: .image, mediaType: type.mediaType, byteCount: data.count)
        return PickedMaterial(attachment: attachment, data: data)
    }

    public func imageData(_ image: RoomImage) -> Data? { try? state.persistence?.loadAttachment(id: image.attachment.id) }

    /// Asks a member who runs on Codex for one picture. A failed or stopped request is never re-sent.
    public func generateImage(request: String, references: [RoomImage], in room: TeamRoom?,
                              onStart: () -> Void) {
        _ = submitImage(request: request, references: references.map(LoungeImageReference.init(stored:)),
                        in: room?.id, onStart: onStart)
    }

    /// Publish new references together with the room entry. A rejection leaves the sheet intact.
    package func submitImage(request: String, references: [LoungeImageReference], in roomID: UUID?,
                             onStart: () -> Void) -> Bool {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, request.count <= 4_000, references.count <= LoungeImageReference.limit,
              let roomID, let index = archive.rooms.firstIndex(where: { $0.id == roomID }),
              let member = availableMember(in: archive.rooms[index]) else { return false }
        do { try PrivacyGuard.validatePrompt(request) }
        catch { services.report(.failure(error)); return false }
        let images = references.map(\.image)
        let picks = references.compactMap(\.picked)
        let entryID = UUID(), runID = UUID()
        var next = archive
        next.rooms[index].entries.append(RoomEntry(speaker: .user, displayName: archiveText(.owner), body: request,
                                                   isImageRequest: true, images: images))
        next.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: member.agent, displayName: member.name,
                                                   body: "正在畫圖……", delivery: .inProgress, isImageRequest: true))
        next.rooms[index].updatedAt = .now
        if next.rooms[index].entries.count == 2 { next.rooms[index].title = TopicNaming.title(from: request) }
        if !picks.isEmpty {
            guard let store = state.persistence else { return false }
            do { try store.save(next, adding: picks) }
            catch let failure as AttachmentRollbackError {
                services.report(.imageCleanupFailed(remaining: failure.remaining))
                return false
            }
            catch {
                services.report(.imageSaveFailed(error))
                return false
            }
        }
        archive = next
        onStart()
        services.activity.roomRunning = true
        cancelled = false
        pending = (nil, roomID, entryID)
        if picks.isEmpty { persist() }
        let prompt = GeneratedImages.prompt(request: request, member: member, team: archive.members,
                                            ownerName: archive.settings.ownerName, references: images.count)
        let settings = archive.settings
        Task {
            defer {
                pending = nil
                services.activity.roomRunning = false
                persist()
            }
            guard !cancelled else { return }
            var scratch: URL?
            defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
            do {
                let prepared = try AttachmentPreparation.prepare(images.map(\.attachment), from: state.persistence)
                scratch = prepared.scratch
                services.runner.reserve(runID)
                pending?.id = runID
                let result = try await services.runner.runDetailed(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                    fallbackWorkspace: services.workspace, access: .readOnly,
                    options: CLIRunOptions(attachments: prepared.files, imageGeneration: true), onUpdate: { _ in })
                guard !cancelled else { return } // Stop already settled the bubble.
                let images = try saveGeneratedImages(result.images)
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                archive.finishRoomReply(roomID: roomID, entryID: entryID,
                                             text: text.isEmpty ? "畫好了。" : String(text.prefix(4_000)), delivery: .completed)
                if let room = archive.rooms.firstIndex(where: { $0.id == roomID }),
                   let entry = archive.rooms[room].entries.firstIndex(where: { $0.id == entryID }) {
                    archive.rooms[room].entries[entry].images = images
                    // Codex's continued room conversation never sees its own lines; start it afresh.
                    archive.rooms[room].sessions[member.agent.rawValue] = nil
                }
                services.notify(.imageReady(member: member.name), text)
            } catch {
                guard !cancelled else { return }
                archive.finishRoomReply(roomID: roomID, entryID: entryID,
                                             text: "圖片沒有完成，沒有自動重送：" + error.localizedDescription, delivery: .failed)
            }
        }
        return true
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
