import AIROOMCore
import AIROOMWording
import Foundation

/// Deleting a project, and deletions that were cut off between saving and moving the copies away.
/// Looking for those reads the disk, so it is done when something about it can have changed.
@MainActor
final class ProjectDeletions {
    private let door: ProjectDoor
    private var host: WorkstationHost { door.host }
    private var found: (basis: Basis, projects: [InterruptedProject], problem: String?)?
    private struct Basis: Equatable { let canDelete: Bool, flows: [UUID], storage: StorageStatus }

    init(door: ProjectDoor) { self.door = door }

    struct Interrupted: Encodable, Equatable, Identifiable {
        let id: UUID, title: String
        /// The copies are where they were, so the project can be brought back.
        let copies: String?, canDismiss: Bool
    }
    private struct Which: Decodable { let project: UUID }

    private func look() -> [InterruptedProject] {
        let basis = Basis(canDelete: host.projectFlow.canDelete, flows: host.archive.projectFlows.map(\.id), storage: host.storage)
        if let found, found.basis == basis { return found.projects }
        do { found = (basis, try host.projectFlow.interruptedProjects(), nil) }
        catch { found = (basis, [], door.words.projectFailure(error)) }
        return found?.projects ?? []
    }

    func entries() -> [ViewContent.Entry] {
        ViewContent.list(look().map { Interrupted(id: $0.id, title: $0.title, copies: $0.copies?.path, canDismiss: $0.canDismiss) })
    }
    /// Why they could not be looked for.
    var problem: String? { _ = look(); return found?.problem }

    func add(to commands: HostCommands, changed: @escaping () -> Void) {
        // Inspect only the project the owner asked to delete. Cancellation
        // needs no host call and opening the project list needs no scan.
        commands.onAsk("projects.deletionNotice") { [self] (with: Which) in
            let flow = try idleForDeletion(with.project)
            try door.requireClearWrite(flow.id)
            let backups = host.projectFlow.retainedBackups(flow.id)
            return ProjectDeletionPresentation(language: door.words.language).notice(backups)
        }
        commands.on("projects.delete") { [self] (with: Which) in
            let flow = try idleForDeletion(with.project)
            var isDone = false
            defer { found = nil; changed() }
            try door.requireClearWrite(flow.id)
            try door.carryOut { isDone = host.projectFlow.delete(flow.id) }
            guard isDone else { throw door.refusal(.notCarriedOut) }
        }
        // The owner may have put the folder back from the Recycle Bin.
        commands.on("projects.lookForInterrupted") { [self] (_: Nothing) in
            found = nil
            changed()
        }
        commands.on("projects.recover") { [self] (with: Which) in
            defer { found = nil; changed() }
            try free()
            do { try host.projectFlow.restoreInterruptedProject(with.project) }
            catch { throw HostError("failed", door.words.projectFailure(error)) }
        }
        commands.on("projects.dismiss") { [self] (with: Which) in
            // The record the owner saw; the core refuses when it is another by now.
            guard let item = look().first(where: { $0.id == with.project }) else { throw door.refusal(.noSuchProject) }
            defer { found = nil; changed() }
            try free()
            do { try host.projectFlow.dismissInterruptedProject(item) }
            catch { throw HostError("failed", door.words.projectDismissal(error)) }
        }
    }

    private func idleForDeletion(_ id: UUID) throws -> ProjectFlow {
        let flow = try door.idle(id)
        guard host.projectFlow.canDelete else { throw HostError("notSaving", door.words.project(.storageUnavailable)) }
        return flow
    }

    private func free() throws {
        try host.mustBePersistent()
        guard !host.activity.flowRunning else { throw door.refusal(.running) }
    }
}
