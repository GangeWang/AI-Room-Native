import AIROOMCore
import Foundation

/// What a work copy of a folder will leave out, for any page where a folder is chosen. The
/// answer belongs to the folder asked about, so it is not part of a view.
@MainActor
struct WithheldFilesCalls {
    struct File: Encodable {
        let path: String, isDirectory: Bool, reason: String, digest: String?
        let isReleasable: Bool, isReleased: Bool
    }
    private struct Folder: Decodable { let folder: String }
    private struct Release: Decodable { let folder: String, path: String, reason: String, digest: String?, released: Bool }

    let host: WorkstationHost

    func add(to commands: HostCommands) {
        commands.onLater("withheld.survey") { (with: Folder) in
            let folder = URL(fileURLWithPath: (Self.trimmed(with.folder) as NSString).expandingTildeInPath)
            var isDirectory: ObjCBool = false
            // A path that is still being typed is not a failure.
            guard !Self.trimmed(with.folder).isEmpty, FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return [File]() }
            do {
                let found = try await Task.detached(priority: .utility) { try WorkspaceStaging.survey(folder, releases: ReleasedFiles()) }.value
                let settings = host.archive.settings
                return found.map { File(path: $0.path, isDirectory: $0.isDirectory, reason: $0.reason.rawValue, digest: $0.digest,
                                        isReleasable: $0.reason.releasable, isReleased: settings.isReleased($0)) }
            } catch { throw HostError("failed", HostWords(host).error(error)) }
        }
        commands.on("withheld.release") { (with: Release) in
            guard let reason = WithholdReason(rawValue: with.reason), reason.releasable, let digest = with.digest else { throw HostError("notReleasable") }
            try host.mustBeEditable()
            host.preferences.setReleased(WithheldFile(path: with.path, reason: reason, digest: digest), in: Self.trimmed(with.folder), released: with.released)
        }
    }

    private static func trimmed(_ folder: String) -> String { folder.trimmingCharacters(in: .whitespacesAndNewlines) }
}
