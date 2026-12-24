import Foundation

/// Whether a path really stays below a folder, after following links.
public enum FolderBoundary {
    /// Where the file at `path` lands, when that is below `folder`. Read this
    /// instead of `path`: a link could be changed after the check.
    ///
    /// Takes text, not a URL: making a URL already asks Windows about the path,
    /// and with it any computer the path names.
    public static func landing(of path: String, in folder: URL) -> URL? {
        #if os(Windows)
        guard let base = WindowsLandingPath.of(folder.path), sharesRoot(path, folder.path, base),
              let landing = WindowsLandingPath.of(path), PathRules.windows.relative(landing, to: base) != nil else { return nil }
        return URL(fileURLWithPath: landing, isDirectory: false)
        #else
        let landing = URL(fileURLWithPath: path).resolvingSymlinksInPath(), root = folder.resolvingSymlinksInPath().path
        return landing.path.hasPrefix(root.hasSuffix("/") ? root : root + "/") ? landing : nil
        #endif
    }

    #if os(Windows)
    /// The names from `folder` down to `path`, when Windows opens exactly those:
    /// no link on the way, no short name, stream or device. A relative path
    /// starts at `folder`. nil when it is not below the folder.
    public static func plainNames(to path: String, in folder: URL) -> [String]? {
        let rules = PathRules.windows
        let full = rules.isAbsolute(path) || rules.startsWithSeparator(path) ? path : rules.join(folder.path, path)
        guard !rules.endsWithSeparator(path), let base = WindowsLandingPath.of(folder.path), let spelled = folded(full) else { return nil }
        // The same names on another drive are another folder.
        let starts = [folder.path, base].filter { rules.haveSameRoot(full, $0) }.compactMap(folded)
        guard let start = starts.first(where: { spelled.count > $0.count && same(spelled.prefix($0.count), $0[...]) }) else { return nil }
        let names = Array(spelled.dropFirst(start.count))
        guard names.allSatisfy(rules.isPlainName),
              let landing = WindowsLandingPath.of(rules.join(base, names.joined(separator: "/"))),
              let landed = rules.relative(landing, to: base), same(rules.names(in: landed)[...], names[...]) else { return nil }
        return names
    }

    private static func sharesRoot(_ path: String, _ folder: String, _ landing: String) -> Bool {
        PathRules.windows.haveSameRoot(path, folder) || PathRules.windows.haveSameRoot(path, landing)
    }

    /// The names of an absolute path without its `.` and `..` steps.
    private static func folded(_ path: String) -> [String]? {
        guard let names = PathRules.windows.rooted(path)?.names else { return nil }
        var kept: [String] = []
        for name in names where name != "." {
            if name != ".." { kept.append(name) } else if kept.popLast() == nil { return nil }
        }
        return kept
    }

    private static func same(_ first: ArraySlice<String>, _ second: ArraySlice<String>) -> Bool {
        first.count == second.count && zip(first, second).allSatisfy(WindowsLandingPath.isSameName)
    }
    #endif
}
