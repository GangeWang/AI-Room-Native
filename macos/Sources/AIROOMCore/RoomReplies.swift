import Foundation

public extension SavedState {
    /// Streams a member's partial reply into its bubble while the bubble is still in progress.
    /// The text only grows, except that it always replaces the "running" placeholder.
    mutating func updateRoomReply(roomID: UUID, entryID: UUID, text: String) {
        guard let room = rooms.firstIndex(where: { $0.id == roomID }),
              let idx = rooms[room].entries.firstIndex(where: { $0.id == entryID }),
              rooms[room].entries[idx].delivery == .inProgress else { return }
        let old = rooms[room].entries[idx].body
        if old == LocalizedUI.text("執行中……", language: settings.language) || text.count >= old.count {
            rooms[room].entries[idx].body = text
            rooms[room].updatedAt = .now
        }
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
