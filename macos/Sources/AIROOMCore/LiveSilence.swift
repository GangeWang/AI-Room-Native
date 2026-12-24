/// Tells a host that chose to stay quiet from one that could not speak, so a show in which nobody
/// can speak ends instead of broadcasting silence until its turn limit.
struct LiveSilence {
    private let hosts: Int
    /// Hosts whose agent said it has no body to speak through, until they are heard.
    private var missingBodies: [MemberID: String] = [:]
    /// Turns in a row in which the host could not speak.
    private var lostTurns = 0

    init(hosts: Int) { self.hosts = hosts }

    /// Everyone had a turn and lost it. A single host gets a second try.
    var nobodyCanSpeak: Bool { lostTurns >= max(2, hosts) }

    /// A line `member`'s agent reported about itself.
    mutating func noted(_ text: String, by member: MemberID) {
        if AgentNote.read(text, among: [.toolNotConnected, .toolFailed]) != nil { missingBodies[member] = text }
    }

    /// Why `member` could not speak in the turn that just ended; nil when it spoke or chose not to.
    mutating func turnEnded(by member: MemberID, spoke: Bool, failure: String?) -> String? {
        if spoke {
            missingBodies[member] = nil
            lostTurns = 0
            return nil
        }
        let cause = failure ?? missingBodies[member]
        lostTurns = cause == nil ? 0 : lostTurns + 1
        return cause
    }
}
