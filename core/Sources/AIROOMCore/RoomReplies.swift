import Foundation

public extension SavedState {
    /// One progress tracker belongs to one pending entry, never to the whole room.
    @MainActor
    mutating func updateRoomReply(roomID: UUID, entryID: UUID, text: String, progress: ReplyProgress) {
        guard let room = rooms.firstIndex(where: { $0.id == roomID }),
              let idx = rooms[room].entries.firstIndex(where: { $0.id == entryID }),
              rooms[room].entries[idx].delivery == .inProgress, progress.accepts(text) else { return }
        rooms[room].entries[idx].body = text
        rooms[room].updatedAt = .now
    }

    mutating func finishRoomReply(roomID: UUID, entryID: UUID, text: String, delivery: RoomDelivery) {
        guard let room = rooms.firstIndex(where: { $0.id == roomID }),
              let idx = rooms[room].entries.firstIndex(where: { $0.id == entryID }) else { return }
        rooms[room].entries[idx].body = text
        rooms[room].entries[idx].delivery = delivery
        rooms[room].updatedAt = .now
    }

    /// A roundtable's meeting minutes become its conclusion, awaiting the owner's confirmation.
    mutating func finishRoundtableMinutes(_ id: UUID, text: String) {
        guard let topic = roundtableTopics.firstIndex(where: { $0.id == id }) else { return }
        roundtableTopics[topic].conclusion = text
        roundtableTopics[topic].status = .conclusion
        roundtableTopics[topic].calls += 1
    }
}
