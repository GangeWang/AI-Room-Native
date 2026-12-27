import Foundation

/// A room's text and image work share one activity flag and one stop command.
/// Selection stays with the caller. Meetings and scheduled jobs always carry an ID.
@MainActor
package final class LoungeSession: RoundtableDeliberation, StoppableWork {
    package let rooms: LoungeRoomEngine
    package let images: ImageGenerationEngine
    private let state: any SavedStateHolding
    private let services: LoungeRoomServices

    package init(state: any SavedStateHolding, services: LoungeRoomServices) {
        self.state = state
        self.services = services
        rooms = LoungeRoomEngine(state: state, services: services)
        images = ImageGenerationEngine(state: state, services: ImageGenerationServices(
            runner: services.runner, workspace: services.workspace, activity: services.activity,
            report: services.report, notify: services.notify))
    }

    package var isRunning: Bool { services.activity.roomRunning }

    package func stop() {
        rooms.stop()
        images.stop()
    }

    package func generateImage(request: String, references: [LoungeImageReference], in roomID: UUID?,
                               onStart: () -> Void) -> Bool {
        images.submitImage(request: request, references: references, in: roomID) {
            onStart()
            rooms.clearStop()
        }
    }

    package func post(roomID: UUID, question: String, displayName: String) -> Bool {
        rooms.dispatch(roomID: roomID, question: question, target: nil, displayName: displayName)
    }

    package func writeMinutes(by agent: MemberID, in roomID: UUID?) {
        guard let roomID else { return }
        rooms.writeMinutes(by: agent, in: roomID)
    }

    package func makeRoundtable() -> RoundtableEngine {
        var table = RoundtableServices(
            runner: services.runner, workspace: services.workspace, activity: services.activity,
            report: services.report, notify: services.notify)
        if services.confirmManualSends {
            table.sendOwnerMessage = { [rooms] id, text in rooms.send(text, to: id, target: nil, answering: nil) }
        }
        return RoundtableEngine(state: state, deliberation: self, services: table)
    }

    package func makeAutomation(activeRoomID: @escaping @MainActor () -> UUID?,
                                enqueueLive: @escaping @MainActor (UUID, String) -> Bool,
                                quotas: AccountQuotas) -> AutomationEngine {
        AutomationEngine(state: state, services: AutomationServices(
            activeRoomID: activeRoomID, activity: services.activity,
            post: { [rooms] id, text, target, name in
                // An automatic retry must not overwrite the owner's status on every tick.
                rooms.dispatch(roomID: id, question: text, target: target, displayName: name,
                               reportRejection: false)
            },
            enqueueLive: enqueueLive, memberChat: rooms.runMemberChat,
            quotaExhausted: { agent, now in QuotaSignal.blocks(quotas.quota(of: agent), now: now) },
            report: services.report, notify: services.notify))
    }
}

/// Shared by the scheduler and the visible lounge. Drafts remain with the UI.
@MainActor
package final class LoungeSelection {
    private let changes = WillChangeObservers()
    package var id: UUID? { willSet { changes.send() } }

    package init(_ id: UUID?) { self.id = id }

    package func observeWillChange(_ body: @escaping () -> Void) -> WillChangeSubscription {
        changes.observe(body)
    }
}
