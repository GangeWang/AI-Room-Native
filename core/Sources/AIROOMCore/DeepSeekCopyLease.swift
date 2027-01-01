import Foundation

/// Why a temporary DeepSeek copy, or something in its place, is still there.
package enum DeepSeekCopyIssue: Equatable, Sendable {
    /// Provably an unused copy of ours whose removal is still to be finished.
    case interrupted
    /// A copy that a running AI Room has.
    case inUse
    case noRecord, damagedRecord, replaced, notAFolder, busy, denied, tooDeep, unavailable
    /// Not about one copy: the temporary folder could not be searched for them.
    case unsearchable
}

/// The two names beside a copy. They hold neither the project nor the session:
/// the copy's own name is a hash and already public in the temporary folder.
enum DeepSeekCopyNames {
    static let leasePrefix = ".airoom-dsh-lease-", asidePrefix = ".airoom-dsh-aside-"
    static let copyPrefixes = ["airoom-readonly-dsh-", "ad", "ax-"]
    private static let kinds = Set(["airoom-readonly-dsh", "ad", "ax"] + (1...16).map { "ad\($0)" })

    static func lease(_ copy: String) -> String { leasePrefix + copy + ".json" }
    static func aside(_ copy: String) -> String { asidePrefix + copy }

    static func copy(ofLease name: String) -> String? {
        guard name.hasPrefix(leasePrefix), name.hasSuffix(".json") else { return nil }
        let copy = String(name.dropFirst(leasePrefix.count).dropLast(5))
        return isCopy(copy) ? copy : nil
    }

    static func copy(ofAside name: String) -> String? {
        guard name.hasPrefix(asidePrefix) else { return nil }
        let copy = String(name.dropFirst(asidePrefix.count))
        return isCopy(copy) ? copy : nil
    }

    /// Session hints and every other temporary file can never pass.
    static func isCopy(_ name: String) -> Bool {
        guard let dash = name.lastIndex(of: "-"), kinds.contains(String(name[..<dash])) else { return false }
        let key = name[name.index(after: dash)...].utf8
        return key.count == 16 && key.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

/// What the record beside a copy says and what follows from it. The adapter
/// for Windows holds the files; a folder is only ever named here by its identity.
struct DeepSeekCopyLease<Identity: Codable & Equatable> {
    enum Record: Equatable {
        /// Taken, no folder made yet.
        case unused
        case made(Identity)
        case damaged
    }

    enum Place: Equatable { case vacant, folder(Identity), other, unreadable(DeepSeekCopyIssue) }
    enum Spot: Equatable { case slot, aside, record }

    enum Step: Equatable {
        case free
        case moveAside(Identity)
        case erase(Identity)
        case keep(DeepSeekCopyIssue, Spot)
    }

    private struct Body: Codable {
        let folder: Identity
        let format, name: String
    }

    private struct Envelope: Codable {
        let body: Body
        let checksum: Data
    }

    static var limit: Int { 1024 }

    static func encode(_ folder: Identity, name: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let body = Body(folder: folder, format: "airoom-dsh-lease-v1", name: name)
        return try encoder.encode(Envelope(body: body, checksum: ContentHash.sha256(encoder.encode(body))))
    }

    /// The value has to encode to exactly these bytes again, for this name.
    static func decode(_ data: Data, name: String) -> Record {
        if data.isEmpty { return .unused }
        guard data.count <= limit, let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let same = try? encode(envelope.body.folder, name: name), same == data else { return .damaged }
        return .made(envelope.body.folder)
    }

    /// The next step for whoever holds the lease. Nothing is moved or deleted, not
    /// even an empty folder, unless its identity equals the one that was recorded.
    static func next(_ record: Record, slot: Place, aside: Place) -> Step {
        let own: Identity?
        switch record {
        case .damaged: return .keep(.damagedRecord, slot != .vacant ? .slot : aside != .vacant ? .aside : .record)
        case .unused: own = nil
        case .made(let folder): own = folder
        }
        switch aside {
        case .vacant: break
        case .folder(let found) where found == own: return .erase(found)
        case .folder: return .keep(own == nil ? .noRecord : .replaced, .aside)
        case .other: return .keep(.notAFolder, .aside)
        case .unreadable(let issue): return .keep(issue, .aside)
        }
        switch slot {
        case .vacant: return .free
        case .folder(let found) where found == own: return .moveAside(found)
        case .folder: return .keep(own == nil ? .noRecord : .replaced, .slot)
        case .other: return .keep(.notAFolder, .slot)
        case .unreadable(let issue): return .keep(issue, .slot)
        }
    }
}
