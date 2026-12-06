import Foundation

/// The saved command rooms. A room this version cannot read (written by a
/// newer version, or damaged) is kept as raw JSON and written back unchanged,
/// so opening a save never erases rooms it does not understand.
public struct CommandRoomList: Codable, Equatable, Sendable {
    public var rooms: [CommandRoom]
    /// Rooms that did not decode, in their saved form.
    public private(set) var unreadable: [JSONValue]

    public init(_ rooms: [CommandRoom] = []) {
        self.rooms = rooms
        unreadable = []
    }

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var rooms: [CommandRoom] = []
        var unreadable: [JSONValue] = []
        while !container.isAtEnd {
            // A failed decode does not move past the element, so it can be read again as raw JSON.
            if let room = try? container.decode(CommandRoom.self) {
                rooms.append(room.reassigningDuplicateTaskIDs())
            } else {
                unreadable.append(try container.decode(JSONValue.self))
            }
        }
        self.rooms = rooms
        self.unreadable = unreadable
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        for room in rooms { try container.encode(room) }
        for raw in unreadable { try container.encode(raw) }
    }
}
