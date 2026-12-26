import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// The command rooms: the list with what a new one can be made of, and each room by its id
/// (`command-room`). The calls, the way back and the contents of a room have their own types beside this one.
@MainActor
final class CommandRoomsPage: HostPage {
    private let host: WorkstationHost

    init(host: WorkstationHost) { self.host = host }

    struct Row: Encodable, Equatable, Identifiable {
        let id: UUID, title: String, status: String, isBranched: Bool, folder: String, approvals: Int
    }
    /// Who a new room can have.
    struct Offer: Encodable, Equatable {
        struct Commander: Encodable, Equatable { let id: MemberID, title: String }
        struct Member: Encodable, Equatable {
            let look: MemberLook
            /// Without AI Room's tools the commander has to list the files this member will change.
            let usesTools: Bool
        }
        let commanders: [Commander], members: [Member]
        let suggestedCommander: MemberID?, suggestedMembers: [MemberID]
    }
    /// A folder that is not a Git repository yet, and the room that waits for the owner's word on it.
    struct Pending: Encodable, Equatable { let room: UUID, folder: String }

    func add(to views: HostViews, _ commands: HostCommands) {
        let door = CommandRoomDoor(host: host) { views.changed() }
        let review = CommandRoomReview(door: door), content = CommandRoomContent(door: door)
        views.add("command-rooms") { [self] _ in list(door) }
        views.add("command-room") { [host] key in
            UUID(uuidString: key).flatMap(host.commands.room).map { content.content($0, review: review.content($0)) }
        }
        CommandRoomCalls(door: door).add(to: commands)
        review.add(to: commands)
    }

    private func list(_ door: CommandRoomDoor) -> ViewContent {
        let hub = host.commands, names = NamePresentation(language: hub.language)
        let rows = hub.rooms.sorted { $0.updatedAt > $1.updatedAt }.map {
            Row(id: $0.id, title: names.commandRoom($0.title), status: $0.status.rawValue, isBranched: !$0.branch.isEmpty,
                folder: ($0.folder as NSString).lastPathComponent, approvals: $0.pendingApprovals.count)
        }
        return ViewContent(values: [
            "canEdit": door.permitsWork, "offer": offer(),
            "pending": door.permitsWork ? hub.pendingRepository.flatMap(hub.room).map { Pending(room: $0.id, folder: $0.folder) } : nil
        ], lists: ["rooms": ViewContent.list(rows)])
    }

    private func offer() -> Offer {
        let hub = host.commands, words = HostWords(host), enabled = hub.enabledMemberIDs
        let commanders = enabled.filter(hub.canCommand)
        return Offer(commanders: commanders.map { .init(id: $0, title: words.commander(hub.memberName($0), program: hub.executor(of: $0))) },
                     members: enabled.compactMap(host.member).map { .init(look: MemberLook($0), usesTools: hub.usesTools($0.agent)) },
                     suggestedCommander: commanders.contains(.claude) ? .claude : commanders.first, suggestedMembers: Array(enabled.prefix(3)))
    }
}
