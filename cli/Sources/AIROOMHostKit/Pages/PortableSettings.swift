import AIROOMCore
import Foundation

/// 資料與備份: everything in one file sealed with a password, for another computer. A
/// password is used once and kept nowhere.
@MainActor
final class PortableSettings {
    struct Look: Encodable, Equatable {
        let id: String, name: String, exportedAt: Date, holds: SavedDataLook, attachments: Int
        /// The first few folders its topics and projects point at, and how many there are.
        let folders: [String], folderCount: Int
        /// Program paths and a default folder in the file. An import leaves them out.
        let machineSettings: Int
    }
    private struct Sealed: Decodable { let path: String, password: String }
    private struct Which: Decodable { let id: String }

    private let host: WorkstationHost
    private let actions: BackupActions
    private var opened: (export: PortableExport, look: Look)?

    init(host: WorkstationHost, actions: BackupActions) {
        self.host = host
        self.actions = actions
    }

    var values: [String: any Encodable & Equatable] {
        ["import": opened?.look, "exportExtension": PortableExportCodec.fileExtension,
         "minimumPassword": PortableExportCodec.minimumPasswordLength]
    }

    func close() { opened = nil }

    func add(to commands: HostCommands, changed: @escaping @MainActor () -> Void) {
        commands.onAsk("settings.export") { [host, actions] (with: Sealed) in
            try actions.carryOut { _ = host.desk.backups.exportPortable(to: URL(fileURLWithPath: with.path), password: with.password) }
        }
        commands.on("settings.openExport") { [self, host] (with: Sealed) in
            close()
            defer { changed() }
            let file = URL(fileURLWithPath: with.path)
            switch host.desk.backups.openPortable(file, password: with.password) {
            case .success(let export): opened = (export, Look(export, id: with.path, name: file.lastPathComponent))
            case .failure(let error): throw HostError("failed", HostWords(host).error(error))
            }
        }
        commands.on("settings.closeExport") { [self] (_: Nothing) in close(); changed() }
        commands.onAsk("settings.importExport") { [self, host, actions] (with: Which) in
            guard let opened, opened.look.id == with.id else { throw HostError("noSuchExport") }
            try actions.mustAllowRestore()
            defer { changed() }
            let done = try actions.carryOut { host.restore(from: .portable(opened.export)) }
            close()
            return done
        }
    }
}

extension PortableSettings.Look {
    init(_ export: PortableExport, id: String, name: String) {
        let folders = export.state.referencedFolders
        self.init(id: id, name: name, exportedAt: export.createdAt, holds: SavedDataLook(BackupSummary(export.state)),
                  attachments: export.attachments.count, folders: Array(folders.prefix(6)), folderCount: folders.count,
                  machineSettings: export.state.machineSettings.count)
    }
}
