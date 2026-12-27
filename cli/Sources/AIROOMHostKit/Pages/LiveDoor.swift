import AIROOMCore
import AIROOMWording
import Foundation

/// Policy shared by the live view and all of its calls. The show engine is
/// still responsible for the actual turn, delivery and quota decisions.
@MainActor
final class LiveDoor {
    let host: WorkstationHost
    let reports: HostReports
    let studio: HostStudio?
    let setup: LiveStageSetup?
    private(set) var run = UUID()

    init(host: WorkstationHost, studio: HostStudio?, reports: HostReports) {
        self.host = host
        self.studio = studio
        self.reports = reports
        setup = studio.map { device in
            LiveStageSetup(state: host.state, activity: host.activity, stage: { device.stage }, obs: device.obs)
        }
        setup?.requiresSavedChanges = true
        setup?.canConnectAvatar = { [weak self] agent in
            guard let self else { return false }
            return self.canSave && self.stage.vtsEnabled && self.host.enabledMemberIDs.contains(agent)
                && self.stage.character(agent).drivesAvatar
        }
        setup?.canAcceptGrant = { [weak self] previous in
            guard let self, self.canSave, self.stage.vtsEnabled,
                  self.host.enabledMemberIDs.contains(previous.agent) else { return false }
            let now = self.stage.character(previous.agent)
            return now.drivesAvatar && now.vtsPort == previous.vtsPort && now.vtsToken == previous.vtsToken
        }
        host.live.requiresSavedOutput = true
        #if os(Windows)
        // Observe the mutation itself. Two card changes can arrive before the
        // next view refresh, including disabling and immediately re-enabling.
        let prior = host.state.onMembersChange
        host.state.onMembersChange = { [weak self] saved in
            self?.membersChanged(saved)
            prior?(saved)
        }
        #endif
        reports.listen { [weak self] in
            if case .backup(.restored) = $0 { self?.run = UUID() }
            if case .saveFailed = $0, let self {
                self.live.stop()
                if self.studio?.stage.isRehearsing == true { self.studio?.stage.stop() }
            }
        }
    }

    #if os(Windows)
    private func membersChanged(_ saved: SavedState) {
        let enabled = Set(saved.members.filter(\.enabled).map(\.agent))
        if let presenters = live.confirmedHosts, !presenters.isSubset(of: enabled) {
            live.stop()
        }
        setup?.retainLaunchingAvatars(in: enabled)
        guard let stage = studio?.stage else { return }
        for agent in Array(stage.connections.keys) where !enabled.contains(agent) && stage.connection(agent) != .off {
            stage.disconnect(agent)
        }
    }
    #endif

    var words: HostWords { HostWords(host) }
    var config: LiveShowSettings { host.archive.liveShow }
    var stage: LiveStageSettings { host.archive.liveStage }
    var live: LiveShowEngine { host.live }
    var active: Bool { live.isRunning }
    var owners: [MemberID] { live.liveRoom?.participants ?? host.enabledMemberIDs }
    var hosts: [MemberID] {
        let enabled = host.enabledMemberIDs
        return owners.filter { enabled.contains($0) && live.confirmedHosts?.contains($0) != false }
    }
    var canSave: Bool {
        host.isLoaded && host.storage.canPersist && !host.state.lastSaveFailed && host.unverifiedCopy == nil
    }
    var free: Bool {
        !active && studio?.obs.showInProgress != true && studio?.settingUp != true
    }
    var canEdit: Bool { canSave && free }
    var duplicatePort: Bool {
        guard stage.vtsEnabled else { return false }
        let ports = hosts.map(stage.character).filter(\.drivesAvatar).map(\.vtsPort)
        return Set(ports).count != ports.count
    }
    var canStart: Bool {
        guard canEdit, let studio, !studio.blocksRestore, !host.roomRunning, !duplicatePort,
              !config.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return LiveShowPolicy.canStart(participants: owners, enabled: Set(host.enabledMemberIDs), config: config)
    }

    var busy: HostError {
        HostError("busy", words.pick("請等直播、舞台操作和 OBS 輸出都結束後再試。",
                                      "Wait for the show, stage operations and OBS outputs to finish."))
    }
    var stale: HostError {
        HostError("showChanged", words.pick("直播狀態已改變，請先核對目前的設定。", "The show has changed. Check the current settings."))
    }

    func mustSave() throws {
        guard canSave else { throw HostError("notSaving", words.notSaving()) }
    }

    func edit() throws {
        try mustSave()
        guard free else { throw busy }
    }

    func member(_ id: MemberID) throws {
        guard host.enabledMemberIDs.contains(id) else {
            throw HostError("noMember", words.pick("這位成員目前未啟用。", "This member is not enabled."))
        }
    }

    func whileOnAir(_ current: UUID) throws {
        try mustSave()
        guard current == run, active else { throw stale }
    }

    func start(run: UUID, topic: String, hosts: [MemberID], output: OBSSettings.Output, port: Int?) throws {
        try edit()
        let obs = stage.obs
        guard run == self.run, topic == config.topic, hosts == self.hosts,
              output == (obs.enabled ? obs.output : .none),
              port == (obs.enabled ? obs.port : nil) else { throw stale }
        guard canStart else { throw busy }
        self.run = UUID()
        try perform {
            #if os(Windows)
            live.start(confirmedHosts: Set(hosts))
            #else
            live.start()
            #endif
            return active
        }
    }

    func perform(_ action: () -> Bool) throws {
        var accepted = false
        let results = reports.during({ accepted = action() }) {
            if case .live(let value) = $0 { value } else { nil }
        }
        guard accepted else {
            try mustSave()
            if let failure = results.last {
                throw HostError("failed", LivePresentation(language: words.language).text(failure))
            }
            throw stale
        }
        for report in results { reports.other(.live(report)) }
    }
}
