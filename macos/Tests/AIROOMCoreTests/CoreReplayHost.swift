import Foundation
import AIROOMCore

/// The single member and the controlled clock belong to this replay fixture.
@MainActor
final class DeskReplayHost {
    private let desk: HeadlessDeskHost
    private let memberID: MemberID = .claude

    init(store: LocalStateStore, runner: FakeCLIRunner, clock: any DraftSaveScheduling) {
        desk = HeadlessDeskHost(store: store, runner: runner, scheduler: clock)
    }

    var loaded: Bool { desk.isLoaded }
    var preferences: WorkstationSettings { desk.preferences }
    var status: StorageStatus { desk.storage }
    var pending: Bool { desk.unverifiedCopy != nil }
    var canRestore: Bool { desk.canRestore }
    var quitReason: QuitConfirmation.Reason? { desk.quitReason }
    var busy: Bool { desk.isBusy(memberID) }
    var member: MemberCard? { desk.member(memberID) }
    var draft: String {
        get { desk.draft(for: memberID) }
        set { desk.setDraft(newValue, for: memberID) }
    }

    func draftChanged() { desk.draftChanged(memberID) }
    func submit() { desk.submit(to: memberID) }
    func edit(_ card: MemberCard) { desk.updateMember(card) }
    func restore(_ file: URL) { desk.restore(from: .backup(file)) }
    func cancelRestore() { desk.cancelRestore() }
    func confirmRestore() { desk.confirmRestore() }
    func stop() { desk.stop(agent: memberID) }
    func observeWillChange(_ body: @escaping () -> Void) -> () -> Void {
        desk.observeWillChange(body)
    }
}
