/// The desk and pre-restore backups must read the same pending edits.
/// The host supplies its composer and decides when to launch or restore.
@MainActor
package struct DeskSession {
    package let engine: DeskEngine
    package let editing: DeskDraftCoordinator
    package let backups: BackupCenter

    package init(state: ArchiveState, composer: any DeskComposer, services: DeskServices,
                 deskWorkspace: DeskWorkspace? = nil, scheduler: (any DraftSaveScheduling)? = nil,
                 fileAccess: (any ScopedFileAccess)? = nil,
                 reportBackup: @escaping @MainActor (BackupReport) -> Void) {
        #if os(Windows)
        // A Windows desk accepts the send only after confirming this specific write.
        var services = services
        services.saveSubmission = state.persistConfirmed
        #endif
        engine = DeskEngine(state: state, services: services, deskWorkspace: deskWorkspace)
        editing = DeskDraftCoordinator(engine: engine, composer: composer, scheduler: scheduler,
                                       fileAccess: fileAccess, report: services.report)
        backups = BackupCenter(state: state, drafts: editing.drafts, fileAccess: fileAccess,
                               report: reportBackup)
    }
}
