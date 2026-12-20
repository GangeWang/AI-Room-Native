import Combine
import Foundation
import AIROOMCore
@testable import AIROOMNative

/// Mac side of DeskReplayTests. Exercise the same entry points as the UI, without background work.
@MainActor
final class DeskReplayHost {
    private let model: WorkbenchModel

    init(store: LocalStateStore, runner: FakeCLIRunner, clock: any DraftSaveScheduling) {
        model = WorkbenchModel(store: store, startsBackgroundWork: false, runner: runner, draftScheduler: clock)
    }

    var loaded: Bool { model.lifecycle.host.isLoaded }
    var preferences: WorkstationSettings { model.preferences }
    var status: StorageStatus { model.archiveStore.storage }
    var pending: Bool { model.lifecycle.host.unverifiedCopy != nil }
    var busy: Bool { model.desk.isBusy(.claude) }
    var canRestore: Bool { model.lifecycle.host.canRestore }
    var quitReason: QuitConfirmation.Reason? { QuitConfirmation.reason(for: model) }
    var member: MemberCard? { model.archiveStore.card(.claude) }
    var draft: String {
        get { model.desk.chatDrafts[.claude] ?? "" }
        set { model.desk.chatDrafts[.claude] = newValue }
    }

    func draftChanged() { model.desk.draftChanged(.claude) }
    func submit() { model.desk.submit(to: .claude) }
    func edit(_ card: MemberCard) { model.updateMember(card) }
    func restore(_ file: URL) { model.restore(from: file) }
    func cancelRestore() { model.cancelUnverifiedRestore() }
    func confirmRestore() { model.confirmUnverifiedRestore() }
    func stop() { model.desk.stop(agent: .claude) }

    func observeWillChange(_ body: @escaping () -> Void) -> () -> Void {
        let subscription = model.archiveStore.objectWillChange.sink { body() }
        return { subscription.cancel() }
    }
}
