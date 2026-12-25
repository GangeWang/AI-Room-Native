import Foundation

/// The rulings on a task that still count: the last one on each finding. The author's request, the reviewer's request and
/// the check of new disputes all go by this, so that nobody is told the opposite of what was decided.
///
/// Read it from the saved task. A request may show shortened texts, and there two findings can look the same.
struct FlowRulingsInForce {
    /// Rulings against the author on findings that are open now, by the number of the open finding. These have to be
    /// fixed and cannot be disputed again.
    private(set) var upheld: [String: FlowRuling] = [:]
    /// Findings decided for the author, which reviewers leave alone. The oldest ruling comes first.
    var settled: [FlowFinding]
    /// Findings that reviewers do have to look at: the open ones and those decided for the review.
    private let unsettled: [FlowFinding]

    init(_ task: FlowTask) { self.init(open: task.openFindings, rulings: task.rulings) }

    init(open: [FlowFinding], rulings: [FlowRuling]) {
        let last = rulings.enumerated().filter { n, ruling in
            !rulings[(n + 1)...].contains { $0.finding.isSameMatter(as: ruling.finding) }
        }.map(\.element)
        let settled = last.filter { $0.verdict == .author }.map(\.finding), against = last.filter { $0.verdict == .review }
        for finding in open {
            upheld[finding.id] = against.first { $0.finding.isSameMatter(as: finding) }
        }
        self.settled = settled
        unsettled = open.filter { finding in !settled.contains { $0.isSameMatter(as: finding) } } + against.map(\.finding)
    }

    /// The same decisions with shorter texts. A settled finding that now reads like an unsettled one is left out: at worst
    /// it comes up once more, while the reviewer would otherwise pass over the other one.
    func abridged(to length: Int) -> FlowRulingsInForce {
        let others = unsettled.map { $0.abridged(to: length) }
        var short = self
        short.upheld = upheld.mapValues { ruling in
            var ruling = ruling
            ruling.note = ruling.note?.abridged(to: length)
            return ruling
        }
        short.settled = settled.map { $0.abridged(to: length) }.filter { finding in !others.contains { $0.isSameMatter(as: finding) } }
        return short
    }
}

private extension FlowFinding {
    /// Every review numbers its findings from f1 again and weighs them anew. Neither says which finding it is.
    func isSameMatter(as other: FlowFinding) -> Bool { location == other.location && request == other.request }
}
