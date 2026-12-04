import Foundation

/// Read-only dynamic tools. The workspace descriptor stays pinned for the
/// session, and WorkspaceDirectory opens every relative component without links.
final class CommandWorktreeReader {
    private let directory: WorkspaceDirectory

    init(root: URL) throws {
        directory = try WorkspaceDirectory(root.resolvingSymlinksInPath())
    }

    static var tools: [[String: Any]] {
        [
            tool("list_worktree_directory", "List up to 200 entries in a project directory. Omit path for the project root.", required: false),
            tool("read_worktree_file", "Read up to 64 KiB of a UTF-8 text file in the project.", required: true),
        ]
    }

    private static func tool(_ name: String, _ description: String, required: Bool) -> [String: Any] {
        [
            "type": "function", "name": name, "description": description,
            "inputSchema": [
                "type": "object", "additionalProperties": false,
                "required": required ? ["path"] : [],
                "properties": ["path": ["type": "string", "description": "A worktree-relative path."]],
            ],
        ]
    }

    func reply(to params: [String: Any]) -> [String: Any] {
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        let requested = arguments["path"] as? String ?? ""
        do {
            switch params["tool"] as? String {
            case "list_worktree_directory":
                let path = requested.isEmpty || requested == "." ? "" : try relativePath(requested)
                let entries = try directory.listEntries(path, limit: 200)
                let data = try JSONEncoder().encode(entries)
                return Self.result(String(decoding: data, as: UTF8.self), success: true)
            case "read_worktree_file":
                return Self.result(try directory.readText(relativePath(requested), limit: 65_536), success: true)
            default:
                return Self.result("This worktree tool is unavailable.", success: false)
            }
        } catch {
            return Self.result("Unable to read that worktree path.", success: false)
        }
    }

    private func relativePath(_ path: String) throws -> String {
        guard let normalized = WorktreePath.normalize(path) else { throw WorkspaceError.unsafeFile(path) }
        return normalized
    }

    private static func result(_ text: String, success: Bool) -> [String: Any] {
        ["success": success, "contentItems": [["type": "inputText", "text": text]]]
    }
}
