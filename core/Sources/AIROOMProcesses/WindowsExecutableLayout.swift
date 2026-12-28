import Foundation

/// Where the vendors' own installers put their programs on Windows. The paths
/// are looked up again for every run: the desktop apps replace their copies.
/// Compiled everywhere, so that the order is tested on every host.
package struct WindowsExecutableLayout {
    private let variables: [String: String]
    private let home: String
    private let files: FileManager

    /// Windows does not distinguish the case of variable names.
    package init(environment: [String: String], home: String, files: FileManager = .default) {
        variables = Dictionary(environment.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        self.home = home
        self.files = files
    }

    package func variable(_ name: String) -> String? { variables[name].flatMap { $0.isEmpty ? nil : $0 } }
    private var localData: String { variable("LOCALAPPDATA") ?? home + "/AppData/Local" }
    private var roamingData: String { variable("APPDATA") ?? home + "/AppData/Roaming" }

    /// The Claude app keeps its own Claude Code, one folder per version. The app
    /// from the Microsoft Store has used two places for it.
    package var claude: [String] {
        let store = "claude_pzs8sxrjxfjjc"
        return ["\(localData)/Claude-Data/\(store)/claude-code",
                "\(localData)/Packages/\(store.prefix(1).uppercased() + store.dropFirst())/LocalCache/Roaming/Claude/claude-code",
                "\(roamingData)/Claude/claude-code"].flatMap { parent in
            versions(in: parent).flatMap { version -> [String] in
                let base = "\(parent)/\(version)"
                // <version>/<hash>/claude.exe. The updater marks a copy it has checked.
                let hashes = folders(in: base).filter { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }.sorted()
                let checked = hashes.filter { files.fileExists(atPath: "\(base)/\($0)/.verified") }
                return (checked + hashes.filter { !checked.contains($0) }).map { "\(base)/\($0)/claude.exe" }
                    + ["\(base)/claude.exe", "\(base)/claude/claude.exe"]
            }
        } + ["\(home)/.local/bin/claude.exe"]
    }

    /// The ChatGPT app cannot be started from its own folder, so it keeps a copy
    /// of Codex that can. Newer copies are in newer folders with random names.
    package var codex: [String] {
        let staged = "\(localData)/OpenAI/Codex/bin"
        func changed(_ name: String) -> Date {
            (try? files.attributesOfItem(atPath: "\(staged)/\(name)")[.modificationDate] as? Date) ?? .distantPast
        }
        return folders(in: staged).map { ($0, changed($0)) }.sorted { ($0.1, $0.0) > ($1.1, $1.0) }.map { "\(staged)/\($0.0)/codex.exe" }
            + ["\(localData)/Programs/OpenAI/Codex/bin/codex.exe"]
    }

    package var antigravity: [String] {
        let packages = "\(localData)/Microsoft/WinGet/Packages"
        return folders(in: packages).filter { $0.lowercased().hasPrefix("google.antigravitycli") }.sorted().map { "\(packages)/\($0)/agy.exe" }
            + ["\(localData)/agy/bin/agy.exe", "\(home)/.local/bin/agy.exe"]
    }

    /// What Windows itself and its shells need, and nothing a member could write to.
    package var systemPath: [String] {
        let root = (variable("SYSTEMROOT") ?? variable("WINDIR") ?? "C:\\Windows").replacingOccurrences(of: "/", with: "\\")
        return ["\(root)\\System32", root, "\(root)\\System32\\Wbem", "\(root)\\System32\\WindowsPowerShell\\v1.0"]
    }

    private func folders(in parent: String) -> [String] {
        ((try? files.contentsOfDirectory(atPath: parent)) ?? []).filter { name in
            var isDirectory: ObjCBool = false
            return files.fileExists(atPath: "\(parent)/\(name)", isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    /// Folder names that are version numbers, the highest first: 2.1.355 before 2.1.78.
    private func versions(in parent: String) -> [String] {
        folders(in: parent).compactMap { name -> (String, [Int])? in
            let pieces = name.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard (2...4).contains(pieces.count), !pieces.contains(where: { $0 == nil || $0! < 0 }) else { return nil }
            return (name, pieces.compactMap { $0 } + Array(repeating: 0, count: 4 - pieces.count))
        }.sorted { a, b in a.1 == b.1 ? a.0 > b.0 : b.1.lexicographicallyPrecedes(a.1) }.map(\.0)
    }
}
