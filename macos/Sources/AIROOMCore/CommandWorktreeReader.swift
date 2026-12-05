import Foundation
import CoreFoundation

/// Read-only dynamic tools. The workspace descriptor stays pinned for the
/// session, and WorkspaceDirectory opens every relative component without links.
final class CommandWorktreeReader {
    private let directory: WorkspaceDirectory

    init(root: URL) throws {
        directory = try WorkspaceDirectory(root.resolvingSymlinksInPath())
    }

    static var tools: [[String: Any]] {
        [
            tool("list_worktree_directory", "List up to 200 entries. Omit path for the project root. Pass the returned nextAfter as after to continue.",
                 required: [], extra: ["after": ["type": "string", "description": "The nextAfter cursor returned for the same directory."]]),
            tool("read_worktree_file", "Read up to 64 KiB of a UTF-8 text file. Pass the returned nextOffset as offset to continue.",
                 required: ["path"], extra: ["offset": ["type": "integer", "minimum": 0,
                                                        "description": "A byte offset returned for the same file. Omit it to start at the beginning."]]),
        ]
    }

    private static func tool(_ name: String, _ description: String, required: [String], extra: [String: Any]) -> [String: Any] {
        var properties = extra
        properties["path"] = ["type": "string", "description": "A worktree-relative path."]
        return [
            "type": "function", "name": name, "description": description,
            "inputSchema": ["type": "object", "additionalProperties": false, "required": required, "properties": properties],
        ]
    }

    func reply(to params: [String: Any]) -> [String: Any] {
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        let requested = arguments["path"] as? String ?? ""
        do {
            switch params["tool"] as? String {
            case "list_worktree_directory":
                let path = requested.isEmpty || requested == "." ? "" : try relativePath(requested)
                let after = arguments["after"] as? String
                if arguments["after"] != nil, after == nil {
                    return Self.result("Expected the nextAfter cursor from the previous page.", success: false)
                }
                let page = try directory.listEntries(path, after: after, limit: 200)
                return try Self.pageResult(page)
            case "read_worktree_file":
                let offset: Int
                if let value = arguments["offset"] {
                    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                          let bytes = value as? Int, bytes >= 0 else {
                        return Self.result("Expected a nonnegative byte offset.", success: false)
                    }
                    offset = bytes
                } else {
                    offset = 0
                }
                let page = try directory.readText(relativePath(requested), offset: offset, limit: 65_536)
                return try Self.pageResult(page)
            default:
                return Self.result("This worktree tool is unavailable.", success: false)
            }
        } catch {
            return Self.result("Unable to read that worktree path.", success: false)
        }
    }

    private static func pageResult(_ page: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(page)
        return result(String(decoding: data, as: UTF8.self), success: true)
    }

    private func relativePath(_ path: String) throws -> String {
        guard let normalized = WorktreePath.normalize(path) else { throw WorkspaceError.unsafeFile(path) }
        return normalized
    }

    private static func result(_ text: String, success: Bool) -> [String: Any] {
        ["success": success, "contentItems": [["type": "inputText", "text": text]]]
    }
}
