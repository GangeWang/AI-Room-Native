import AIROOMCore
import AIROOMWording
import Foundation

/// Reading the page never creates a room, probes a device or starts a show.
@MainActor
final class LivePage: HostPage {
    private let door: LiveDoor
    private let entries: LoungeEntries
    private let controls: StageControls

    init(host: WorkstationHost, studio: HostStudio?, reports: HostReports) {
        door = LiveDoor(host: host, studio: studio, reports: reports)
        entries = LoungeEntries(host: host)
        controls = StageControls(door: door)
    }

    private struct Topic: Decodable { let text: String }
    private struct Pace: Decodable { let delay: Int, turns: Int, minutes: Int }
    private struct Host: Decodable { let agent: MemberID, included: Bool }
    private struct Start: Decodable {
        let run: UUID, topic: String, hosts: [MemberID], output: OBSSettings.Output, port: Int?
    }
    private struct Line: Decodable { let run: UUID, text: String }
    private struct Viewer: Decodable { let run: UUID, name: String, text: String }
    private struct Previous: Decodable { let run: UUID, confirmed: Bool? }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("live") { [self] _ in content() }
        controls.add(to: commands) { [weak views] in views?.changed() }
        commands.onAsk("live.topic") { [door] (with: Topic) in
            try door.edit()
            door.live.updateConfig { $0.topic = with.text }
            try door.mustSave()
            return door.config.topic
        }
        commands.on("live.pace") { [door] (with: Pace) in
            try door.edit()
            door.live.updateConfig {
                $0.turnDelaySeconds = with.delay
                $0.maxTurns = with.turns
                $0.maxDurationMinutes = with.minutes
            }
            try door.mustSave()
        }
        commands.on("live.host") { [door] (with: Host) in
            try door.edit()
            try door.member(with.agent)
            guard door.owners.contains(with.agent) != with.included else { return }
            door.live.setParticipant(with.agent, included: with.included)
            try door.mustSave()
        }
        commands.on("live.start") { [door] (with: Start) in
            try door.start(run: with.run, topic: with.topic, hosts: with.hosts, output: with.output, port: with.port)
        }
        // Stopping and resolving OBS never depend on a healthy archive.
        commands.on("live.stop") { [door] (with: Previous) in
            guard with.run == door.run else { throw door.stale }
            door.live.stop()
        }
        commands.on("live.retryStop") { [door] (with: Previous) in
            guard !door.active, with.run == door.run, let obs = door.studio?.obs, obs.canRetryStop else { throw door.stale }
            obs.retryStop()
        }
        commands.on("live.confirmStop") { [door] (with: Previous) in
            guard !door.active, with.run == door.run, with.confirmed == true,
                  let obs = door.studio?.obs, obs.stopActions != nil else { throw door.stale }
            obs.confirmOutputsStopped()
        }
        commands.on("live.interject") { [door] (with: Line) in
            try door.whileOnAir(with.run)
            try door.perform { door.live.interject(with.text) }
        }
        commands.on("live.viewer") { [door] (with: Viewer) in
            try door.whileOnAir(with.run)
            try door.perform { door.live.enqueueAudience(with.text, name: with.name) }
        }
    }

    struct Show: Encodable, Equatable {
        let run: UUID, room: UUID?, topic: String, hosts: [MemberID]
        let delay: Int, turns: Int, minutes: Int
        let active: Bool, completed: Int, startedAt: Date?
        let subtitle: String, speaker: MemberID?, summary: String
        let canEdit: Bool, canSave: Bool, canStart: Bool, roomBusy: Bool, duplicatePort: Bool
    }

    private func content() -> ViewContent {
        let live = door.live, config = door.config, room = live.liveRoom
        let show = Show(run: door.run, room: room?.id, topic: config.topic, hosts: door.hosts,
                        delay: config.turnDelaySeconds, turns: config.maxTurns, minutes: config.maxDurationMinutes,
                        active: live.isRunning, completed: live.turns, startedAt: live.startedAt,
                        subtitle: live.isRunning ? live.subtitle : "", speaker: live.isRunning ? live.lastSpeaker : nil,
                        summary: config.summary, canEdit: door.canEdit, canSave: door.canSave,
                        canStart: door.canStart, roomBusy: door.host.roomRunning, duplicatePort: door.duplicatePort)
        let stage = StageLook(door)
        return ViewContent(values: ["show": show, "stage": stage.status, "obs": stage.broadcast], lists: [
            "members": stage.members.map { ViewContent.Entry($0.look.id.rawValue, $0) },
            "entries": ViewContent.list(room.map(entries.rows) ?? []),
            "voices": controls.voices.map { ViewContent.Entry($0.id, $0) }
        ])
    }
}
