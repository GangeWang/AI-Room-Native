import Foundation
import AIROOMCore

/// Only the desk operations exercised by the shared scenarios. Both implementations are
/// production hosts. Their adapters stay in the test target.
@MainActor
private protocol ReplayDesk: AnyObject {
    var isLoaded: Bool { get }
    var preferences: WorkstationSettings { get }
    var storage: StorageStatus { get }
    var unverifiedCopy: URL? { get }
    var canRestore: Bool { get }
    var quitReason: QuitConfirmation.Reason? { get }
    func isBusy(_ agent: MemberID) -> Bool
    func member(_ agent: MemberID) -> MemberCard?
    func draft(for agent: MemberID) -> String
    func setDraft(_ text: String, for agent: MemberID)
    func draftChanged(_ agent: MemberID)
    func submit(to agent: MemberID)
    func updateMember(_ card: MemberCard)
    func restore(from source: StateRestorer.Source)
    func cancelRestore()
    func confirmRestore()
    func stopDesk(_ agent: MemberID)
    func observeWillChange(_ body: @escaping () -> Void) -> @MainActor () -> Void
}

extension HeadlessDeskHost: ReplayDesk {
    fileprivate func stopDesk(_ agent: MemberID) { stop(agent: agent) }
}

extension WorkstationHost: ReplayDesk {}

/// The single member and the controlled clock belong to this replay fixture.
@MainActor
final class DeskReplayHost {
    private let desk: any ReplayDesk
    private let memberID: MemberID = .claude

    init(store: LocalStateStore, runner: FakeCLIRunner, clock: any DraftSaveScheduling) {
        desk = HeadlessDeskHost(store: store, runner: runner, scheduler: clock)
    }

    init(workstation: WorkstationHost) {
        desk = workstation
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
    func stop() { desk.stopDesk(memberID) }
    func observeWillChange(_ body: @escaping () -> Void) -> () -> Void {
        desk.observeWillChange(body)
    }
}
