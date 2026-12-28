import AIROOMCore
import Foundation

/// The saved state of the .NET app, read into the core's own. Both kept to the
/// same shape except for the few names and dates below.
struct OldAppState {
    let state: SavedState
    /// What the core has no place for, as paths without list positions.
    let notCarried: [String]
    /// Every attachment something in the state refers to.
    let attachments: Set<UUID>

    /// Fields the .NET app wrote as text and the core keeps as seconds since 2001.
    private static let dates: Set = ["at", "createdAt", "lastFiredAt", "nextAt", "onceAt", "resetAt", "since", "updatedAt"]
    /// The core works these out again from what else is saved.
    static let derived: Set = ["rooms.entries.images.id", "projectFlows.plan.tasks.openFindings.line", "projectFlows.plan.tasks.rulings.finding.line"]

    init(_ json: Data) throws {
        guard var root = try JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw OldWindowsDataError.unreadable("state") }
        root = Self.converted(root) as? [String: Any] ?? root
        if var settings = root["settings"] as? [String: Any], let path = settings.removeValue(forKey: "zCodePath") {
            settings["zcodePath"] = path
            root["settings"] = settings
        }
        if let value = root["scheduleRuns"], !(value is NSNull) {
            guard let runs = value as? [[String: Any]] else { throw OldWindowsDataError.incomplete("scheduleRuns") }
            root["scheduleRuns"] = runs.map { run in
                var run = run
                if let result = run.removeValue(forKey: "result") { run["outcome"] = result }
                return run
            }
        }
        do { state = try JSONDecoder().decode(SavedState.self, from: JSONSerialization.data(withJSONObject: root)) }
        catch DecodingError.dataCorrupted(let context) where context.codingPath.first?.stringValue == "projectFlows" {
            // A corrupt project now fails the whole decode instead of being silently skipped.
            throw OldWindowsDataError.incomplete("projectFlows")
        } catch { throw OldWindowsDataError.unreadable("state") }

        // The core passes over a section it cannot read. Here that would lose it without a word.
        guard let kept = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any] else {
            throw OldWindowsDataError.unreadable("state")
        }
        for (section, value) in root {
            if let list = value as? [Any], list.count != (kept[section] as? [Any])?.count ?? 0 { throw OldWindowsDataError.incomplete(section) }
            for inner in ["messages", "entries"] where Self.count(inner, in: value) != Self.count(inner, in: kept[section]) {
                throw OldWindowsDataError.incomplete("\(section).\(inner)")
            }
        }
        attachments = Self.attachments(in: root)
        var lost: Set<String> = []
        Self.compare(root, kept, at: "", into: &lost)
        notCarried = lost.subtracting(Self.derived).sorted()
    }

    private static func attachments(in value: Any) -> Set<UUID> {
        if let list = value as? [Any] { return list.reduce(into: []) { $0.formUnion(attachments(in: $1)) } }
        guard let object = value as? [String: Any] else { return [] }
        if object["fileName"] is String, object["byteCount"] != nil, let id = (object["id"] as? String).flatMap(UUID.init(uuidString:)) { return [id] }
        return object.values.reduce(into: []) { $0.formUnion(attachments(in: $1)) }
    }

    private static func count(_ name: String, in value: Any?) -> Int {
        (value as? [[String: Any]])?.reduce(0) { $0 + (($1[name] as? [Any])?.count ?? 0) } ?? 0
    }

    private static func converted(_ value: Any) -> Any {
        if let list = value as? [Any] { return list.map(converted) }
        guard let object = value as? [String: Any] else { return value }
        return Dictionary(uniqueKeysWithValues: object.map { name, value in
            if dates.contains(name), let text = value as? String, let date = date(text) { return (name, date.timeIntervalSinceReferenceDate as Any) }
            return (name, converted(value))
        })
    }

    /// .NET writes up to seven digits of a second, more than the system's reader takes.
    static func date(_ text: String) -> Date? {
        guard let match = text.wholeMatch(of: #/(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d+)?(Z|[+-]\d\d:\d\d)/#),
              let whole = ISO8601DateFormatter().date(from: String(match.1 + match.3)) else { return nil }
        return whole.addingTimeInterval(match.2.flatMap { Double("0" + $0) } ?? 0)
    }

    private static func differences(_ old: Any, _ new: Any, at path: String) -> Set<String> {
        var lost: Set<String> = []
        compare(old, new, at: path, into: &lost)
        return lost
    }

    /// Notes every filled-in field of `old` that `new` lacks or holds differently.
    private static func compare(_ old: Any, _ new: Any?, at path: String, into lost: inout Set<String>) {
        if let object = old as? [String: Any] {
            guard let other = new as? [String: Any] else { if !object.isEmpty { lost.insert(path) }; return }
            for (name, value) in object { compare(value, other[name], at: path.isEmpty ? name : path + "." + name, into: &lost) }
        } else if let list = old as? [Any] {
            guard let other = new as? [Any] else { if !list.isEmpty { lost.insert(path) }; return }
            if other.count == list.count {
                for (value, matching) in zip(list, other) { compare(value, matching, at: path, into: &lost) }
            } else {
                // The core may add an entry of its own, such as a built-in member's, but must keep these.
                for value in list { lost.formUnion(other.map { differences(value, $0, at: path) }.min { $0.count < $1.count } ?? [path]) }
            }
        } else if let number = old as? NSNumber {
            guard let other = new as? NSNumber else { if number != 0 { lost.insert(path) }; return }
            if abs(number.doubleValue - other.doubleValue) > 0.000_1 { lost.insert(path) }
        } else if let text = old as? String {
            // Ids are the same in either case.
            if text.lowercased() != (new as? String)?.lowercased(), !text.isEmpty { lost.insert(path) }
        }
    }
}
