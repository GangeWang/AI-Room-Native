import Foundation

/// Keep ordinary names for storage, identity checks and display. Some Windows
/// Foundation calls need the extended spelling even when Data can read the file.
public enum FileAccessPath {
    /// A picker may supply an already extended drive or UNC path. Remove that
    /// prefix only when the name has an unambiguous ordinary spelling.
    public static func ordinary(_ url: URL) throws -> URL {
        #if os(Windows)
        guard url.isFileURL, !url.absoluteURL.path(percentEncoded: true).contains("%00") else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let path = url.path.replacingOccurrences(of: "\\", with: "/")
        guard path.hasPrefix("//?/") else {
            guard PathRules.windows.isAbsolute(path) else { throw CocoaError(.fileReadInvalidFileName) }
            return url
        }
        let raw = String(path.dropFirst(4))
        let unc = raw.hasPrefix("UNC/")
        let name = unc ? "//" + raw.dropFirst(4) : raw
        let rules = PathRules.windows
        guard let (root, names) = rules.rooted(name), root.hasPrefix("//") == unc,
              (!unc || rules.names(in: root).allSatisfy(rules.isPlainName)),
              names.allSatisfy(rules.isPlainName),
              (root + names.joined(separator: "/")).utf16.elementsEqual(name.utf16) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return URL(fileURLWithPath: name, isDirectory: url.hasDirectoryPath)
        #else
        return url
        #endif
    }

    /// Only for the individual Foundation I/O call. Use TransactionFiles for
    /// directory enumeration, which can otherwise report an empty directory.
    public static func url(_ url: URL) throws -> URL {
        #if os(Windows)
        let ordinary = try ordinary(url)
        let path = try filePath(ordinary)
        guard path != ordinary.path else { return ordinary }
        return URL(fileURLWithPath: path, isDirectory: ordinary.hasDirectoryPath)
        #else
        return url
        #endif
    }
}
