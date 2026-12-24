/// Tells a host that chose to stay quiet from one that could not speak, so a show in which nobody
/// can speak ends instead of broadcasting silence until its turn limit.
struct LiveSilence {
    /// Hosts whose agent said it has no body to speak through, until they are heard.
    private var missingBodies: [MemberID: String] = [:]
    /// Turns each host lost since anyone was heard or chose to stay quiet.
    private var lostTurns: [MemberID: Int] = [:]

    /// Every one of `hosts`, those who could speak next, had a turn and lost it. Counted per host: the
    /// rotation starts over when the last speaker is switched off, so one host can lose two turns before
    /// another gets any. A single host gets a second try.
    func nobodyCanSpeak(among hosts: Set<MemberID>) -> Bool {
        let lost = hosts.compactMap { lostTurns[$0] }
        return lost.count == hosts.count && lost.reduce(0, +) >= 2
    }

    /// A line `member`'s agent reported about itself.
    mutating func noted(_ text: String, by member: MemberID) {
        if AgentNote.read(text, among: [.toolNotConnected, .toolFailed]) != nil { missingBodies[member] = text }
    }

    /// Why `member` could not speak in the turn that just ended; nil when it spoke or chose not to.
    mutating func turnEnded(by member: MemberID, spoke: Bool, failure: String?) -> String? {
        if spoke {
            missingBodies[member] = nil
            lostTurns = [:]
            return nil
        }
        let cause = failure ?? missingBodies[member]
        if cause == nil { lostTurns = [:] } else { lostTurns[member, default: 0] += 1 }
        return cause
    }
}
