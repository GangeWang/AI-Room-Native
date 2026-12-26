import Foundation

/// The archive may have stopped saving before this merge. A later requirement can occupy the
/// same position (even with identical text). Keep identities, not the owner's words, beside the copy.
struct FlowMergeReceipt {
    let count: Int
    private let entries: [String]?

    init(count: Int) {
        self.count = max(0, count)
        entries = nil
    }

    init(task: FlowTask) {
        count = task.supplements.count
        entries = task.supplements.indices.map { task.supplementIdentity(at: $0) }
    }

    init?(data: Data) {
        if let n = Int(String(decoding: data, as: UTF8.self)), n >= 0 {
            count = n
            entries = nil
        } else if let ids = try? JSONDecoder().decode([String].self, from: data) {
            count = ids.count
            entries = ids
        } else {
            return nil
        }
    }

    func encoded() throws -> Data {
        if let entries, !entries.isEmpty { return try JSONEncoder().encode(entries) }
        return Data(String(count).utf8)
    }

    func covered(in task: FlowTask) -> Int {
        guard let entries else {
            // A count-only receipt predates per-entry identities. Never skip a new requirement
            // that was appended after reopening the older archive.
            return task.supplements.indices.prefix(count).prefix { task.supplementIDs?[$0] == nil }.count
        }
        return task.supplements.indices.prefix(entries.count).prefix { task.supplementIdentity(at: $0) == entries[$0] }.count
    }

    /// Recover the merged prefix and keep each later addition intact, ahead of dependent work.
    func apply(to plan: inout FlowPlan, at position: Int) {
        let task = plan.tasks[position]
        let covered = covered(in: task)
        let left = task.supplements.dropFirst(covered)
        if let first = left.first {
            // A requirement is at most 2,000 characters. Joining several into the 4,000-character
            // goal would lose text. Keep the others as individual requirements of the follow-up.
            let id = task.supplementIDs?[covered] ?? UUID()
            var follow = FlowTask(id: id, key: "follow-\(id)",
                                  roundKey: task.roundKey, title: String(first.prefix(40)), member: task.member,
                                  goal: first, files: task.files)
            follow.supplements = Array(left.dropFirst())
            follow.supplementIDs = task.supplementIDs.map { ids in
                Dictionary(uniqueKeysWithValues: ids.filter { $0.key > covered }.map { ($0.key - covered - 1, $0.value) })
            }
            // A waiting dependent needs the revised result too.
            for t in plan.tasks.indices where t > position && plan.tasks[t].roundKey == task.roundKey
                && plan.tasks[t].status == .pending && plan.tasks[t].dependencies.contains(task.key) {
                plan.tasks[t].dependencies.append(follow.key)
            }
            plan.tasks.insert(follow, at: position + 1)
        }
        plan.tasks[position].status = .done
        plan.tasks[position].failedAt = nil
        plan.tasks[position].error = nil
        plan.tasks[position].disputes = []
        plan.tasks[position].supplements = Array(task.supplements.prefix(covered))
        plan.tasks[position].supplementIDs = task.supplementIDs?.filter { $0.key < covered }
        plan.tasks[position].supplementsSent = covered
    }
}
