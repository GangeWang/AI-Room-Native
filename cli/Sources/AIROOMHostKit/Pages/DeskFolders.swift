import AIROOMCore
import AIROOMIdentity
import Foundation

/// The folder a topic works in, what a copy of it leaves out, and the way to the program's own app.
@MainActor
final class DeskFolders {
    private let door: DeskDoor
    private var host: WorkstationHost { door.host }
    private var changed: () -> Void = {}
    /// The last look into each folder. Looking takes a while, so the client asks for it.
    private var surveys: [String: Survey] = [:]

    init(door: DeskDoor) { self.door = door }

    private enum Survey {
        case looking, found([WithheldFile]), failed(any Error)
    }
    struct Withheld: Encodable, Equatable {
        struct File: Encodable, Equatable {
            let path: String, isDirectory: Bool
            /// sensitivePath, secretContent, tooLargeToScan or toolFolder.
            let reason: String
            let canRelease: Bool, isReleased: Bool
        }
        let isLooking: Bool, problem: String?, files: [File]
    }
    private struct Folder: Decodable { let agent: MemberID, path: String? }
    private struct Release: Decodable { let agent: MemberID, path: String, isReleased: Bool }
    private struct Place: Encodable { let path: String }
    /// A link that opens the program's desktop app, or the name of an app that has none.
    private struct App: Encodable { var link: String?, name: String }

    func withheld(in folder: String) -> Withheld? {
        switch surveys[folder] {
        case nil: return nil
        case .looking: return Withheld(isLooking: true, problem: nil, files: [])
        case .failed(let error): return Withheld(isLooking: false, problem: door.words.error(error), files: [])
        case .found(let files):
            let settings = host.archive.settings
            return Withheld(isLooking: false, problem: nil, files: files.map {
                .init(path: $0.path, isDirectory: $0.isDirectory, reason: $0.reason.rawValue, canRelease: $0.reason.releasable, isReleased: settings.isReleased($0))
            })
        }
    }

    func add(to commands: HostCommands, changed: @escaping () -> Void) {
        self.changed = changed
        // The client asks when it shows a topic, and again when the topic or its folder is another.
        commands.onLater("desk.look") { [self] (with: DeskDoor.Agent) in
            try door.member(with.agent)
            guard let topic = host.activeTopic(for: with.agent) else { throw HostError("noSuchTopic") }
            if !host.isBusy(with.agent) { host.desk.engine.refresh(topic.id) }
            await look(into: topic.workFolder)
            return Nothing()
        }
        // Without a path: the member's personal folder.
        commands.onAsk("desk.setFolder") { [self] (with: Folder) in
            let topic = try door.openTopic(of: with.agent)
            try door.canSave()
            let folder = with.path.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
            if let folder {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw door.refusal(.noSuchFolder) }
            }
            // The core would start over with the same folder and forget the last round and the conversation.
            guard folder?.path ?? "" != topic.workFolder else { throw door.refusal(.sameFolder) }
            return try door.carryOut { host.desk.engine.setTopicFolder(with.agent, to: folder) }
        }
        commands.onAsk("desk.folder") { [self] (with: DeskDoor.Agent) in
            try door.member(with.agent)
            guard let folder = host.desk.engine.folderURL(for: with.agent) else { throw door.refusal(.noFolder) }
            return Place(path: folder.path)
        }
        commands.on("desk.release") { [self] (with: Release) in
            try door.member(with.agent)
            try door.canEdit()
            guard let folder = host.activeTopic(for: with.agent)?.workFolder, case .found(let files) = surveys[folder],
                  let file = files.first(where: { $0.path == with.path }), file.reason.releasable else { throw door.refusal(.noSuchFile) }
            host.preferences.setReleased(file, in: folder, released: with.isReleased)
            guard host.archive.settings.isReleased(file) == with.isReleased else { throw door.refusal(.closed) }
        }
        // Nothing about the conversation goes along, only the work folder the owner chose in Settings.
        commands.onAsk("desk.app") { [self] (with: DeskDoor.Agent) in
            let card = try door.member(with.agent), executor = host.executor(of: with.agent)
            guard executor != .unavailable else { throw HostError("unavailable", card.unavailableNotice(in: door.words.language)) }
            do {
                let link = try DesktopAppHandoff.newCodeSession(agent: executor, selectedWorkspace: host.archive.settings.workspacePath)
                return App(link: link.absoluteString, name: executor.rawValue)
            } catch DesktopAppHandoff.LinkError.noSessionLink {
                return App(link: nil, name: executor.rawValue)
            } catch { throw HostError("failed", door.words.error(error)) }
        }
    }

    private func look(into folder: String) async {
        guard !folder.isEmpty else { return }
        if case .looking = surveys[folder] { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            surveys[folder] = nil
            changed()
            return
        }
        // What was found stays on the page while it is looked at again.
        if surveys[folder] == nil { surveys[folder] = .looking; changed() }
        // Released files are listed too: each row shows whether it is released.
        let found = await Task.detached(priority: .utility) {
            Result { try WorkspaceStaging.survey(URL(fileURLWithPath: folder), releases: ReleasedFiles()) }
        }.value
        surveys[folder] = switch found { case .success(let files): .found(files); case .failure(let error): .failed(error) }
        changed()
    }
}
