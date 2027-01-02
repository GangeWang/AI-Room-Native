import AIROOMFiles
import Foundation

/// Everything lounge pictures use from outside, passed in so tests can use stand-ins.
public struct ImageGenerationServices {
    public var runner: any CLITaskRunning
    /// The caller retains scope and path checks. A host supplies the byte readers.
    package var readReference: (URL, Int) throws -> MediaFiles.ImageRead? = MediaFiles.readReference
    package var readGenerated: (URL, Int) -> MediaFiles.ImageRead? = MediaFiles.readGenerated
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
                                     text: SystemNote.replyStopped.text(), delivery: .interrupted)
        persist()
    }

    private typealias ReferenceRead = MediaFiles.ImageRead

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
            try services.readReference(url, LoungeImageReference.maxBytes)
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

    /// Exporting a stored picture must wait for the committed bytes.
    public func imageData(_ image: RoomImage) -> Data? { try? state.persistence?.loadAttachment(id: image.attachment.id) }

    package func imagePreview(_ image: RoomImage) -> LocalStateStore.AttachmentPreview {
        state.persistence?.previewAttachment(id: image.attachment.id) ?? .unavailable
    }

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
                                                   body: SystemNote.drawing.text(), delivery: .inProgress, isImageRequest: true))
        next.rooms[index].updatedAt = .now
        if next.rooms[index].entries.count == 2 { next.rooms[index].title = TopicNaming.title(from: request) }
        var rollbackFailed = false
        defer { if !picks.isEmpty { state.afterMaterialTransaction(rollbackFailed: rollbackFailed) } }
        if !picks.isEmpty {
            guard let store = state.persistence else { return false }
            do { try store.saveCandidate(next, adding: picks) }
            catch let failure as AttachmentRollbackError {
                rollbackFailed = true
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
            defer { AttachmentPreparation.removeScratch(scratch) }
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
                                             text: text.isEmpty ? SystemNote.imageDone.text() : String(text.prefix(4_000)), delivery: .completed)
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
                                             text: SystemNote.imageUnfinished.text(error.localizedDescription), delivery: .failed)
            }
        }
        return true
    }

    private func saveGeneratedImages(_ payloads: [GeneratedImagePayload]) throws -> [RoomImage] {
        guard let persistence = state.persistence else { throw StateProtectionError.encryptionUnavailable }
        // Where the Codex we start writes: it gets HOME and never CODEX_HOME (cliEnvironment).
        let home = CLIHost.profileHome.appendingPathComponent(".codex")
        let name = archive.settings.language == .english ? "AIROOM-image" : "AIROOM-圖片"
        return try payloads.prefix(10).map { payload in
            let image = try GeneratedImages.bytes(of: payload, codexHome: home, read: services.readGenerated)
            let attachment = ChatAttachment(fileName: "\(name).\(image.fileExtension)", kind: .image,
                                            mediaType: image.mediaType, byteCount: image.data.count)
            try persistence.storeAttachment(image.data, id: attachment.id)
            return RoomImage(attachment: attachment, revisedPrompt: payload.revisedPrompt)
        }
    }
}
