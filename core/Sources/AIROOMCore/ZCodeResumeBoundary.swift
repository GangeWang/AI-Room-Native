import Foundation

/// A resumed server can keep returning the previous completed turn after
/// session/send. Compare user message identities, never prompts or filenames.
struct ZCodeResumeBoundary {
    private let knownIDs: Set<String>?
    private let latestTime: Int64?

    init(beforeSend snapshot: [String: Any]) throws {
        guard let rows = snapshot["messages"] as? [[String: Any]] else { throw Self.unverifiable }
        let users = rows.compactMap(Self.user)
        let ids = users.compactMap(Self.id)
        let times = users.compactMap(Self.created)
        // A saved continuation must have at least one earlier user turn.
        guard !users.isEmpty else { throw Self.unverifiable }
        knownIDs = ids.count == users.count ? Set(ids) : nil
        latestTime = times.count == users.count ? times.max() : nil
        guard knownIDs != nil || latestTime != nil else { throw Self.unverifiable }
    }

    /// Only this slice is eligible for streaming, completion and file receipts.
    /// Older versions may provide timestamps without message IDs.
    func current(in snapshot: [String: Any]) throws -> [String: Any]? {
        guard let rows = snapshot["messages"] as? [[String: Any]],
              let start = rows.lastIndex(where: { Self.user($0) != nil }),
              let info = Self.user(rows[start]) else { return nil }
        if let id = Self.id(info), let knownIDs {
            guard !knownIDs.contains(id) else { return nil }
            // An older page can contain IDs absent from the initial snapshot.
            if let latestTime, let time = Self.created(info), time < latestTime { return nil }
        } else {
            guard let latestTime, let time = Self.created(info) else { throw Self.unverifiable }
            guard time > latestTime else { return nil }
        }
        return ["messages": Array(rows[start...])]
    }

    private static func user(_ row: [String: Any]) -> [String: Any]? {
        guard let info = row["info"] as? [String: Any], info["role"] as? String == "user" else { return nil }
        return info
    }

    private static func id(_ info: [String: Any]) -> String? {
        guard let id = (info["messageId"] ?? info["id"]) as? String, !id.isEmpty else { return nil }
        return id
    }

    private static func created(_ info: [String: Any]) -> Int64? {
        ((info["time"] as? [String: Any])?["created"] as? NSNumber)?.int64Value
    }

    private static let unverifiable = NativeCLIError.processFailed(FailureNote.zcodeUnverifiable.text())
}
