import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A published AI Room Native release.
public struct ReleaseInfo: Equatable, Sendable {
    /// "0.2.58" (the tag without its leading "v").
    public var version: String
    /// The release page on GitHub.
    public var page: URL
    /// The DMG attached to the release, when there is one.
    public var download: URL?
    public var publishedAt: Date?
}

/// Which releases of the shared list belong to an app (docs/RELEASING.md).
public struct ReleaseKind: Sendable {
    let tagPrefixes: [String]
    /// What the owner installs from. A release without one is skipped.
    let fileExtensions: Set<String>
    /// Where to look when a release names no page of its own.
    let page: URL

    public static let macOS = ReleaseKind(tagPrefixes: ["macos-v", "v"], fileExtensions: ["dmg"], page: UpdateCheck.releasesPage)
    /// Never marked Latest, so the list itself is the fallback.
    public static let windows = ReleaseKind(tagPrefixes: ["windows-v"], fileExtensions: ["zip", "exe", "msi"],
                                            page: URL(string: "https://github.com/\(UpdateCheck.repository)/releases")!)

    func version(tag: String) -> String? {
        guard let prefix = tagPrefixes.first(where: tag.hasPrefix) else { return nil }
        let version = String(tag.dropFirst(prefix.count))
        return UpdateCheck.components(version) == nil ? nil : version
    }
}

/// GitHub answered, but not with a release. Anything else a check throws means that no answer came.
public enum UpdateCheckError: Error, Equatable, Sendable {
    /// Too many requests came from this address. The time is when GitHub takes more, if it said.
    case limited(until: Date?)
    /// Another refusal, an error page, data that cannot be read, or no release for this app.
    case unusable
}

/// Tells the owner a newer release exists. It only reads GitHub's public
/// release list: nothing about the owner is sent, and nothing is downloaded or
/// installed. Opening the release page is left to the owner.
///
/// The repository holds the macOS and the Windows app, so GitHub's single "latest" release
/// may be the other one. Each app reads the list and takes the newest of its own kind:
/// for macOS, tags "v1.2.3" or "macos-v1.2.3" with a DMG attached (docs/RELEASING.md).
public enum UpdateCheck {
    public static let repository = "GangeWang/AI-Room-Native"
    /// The name before the 2026-11-09 rename; GitHub still redirects it.
    static let formerRepository = "GangeWang/AIROOMNative"
    public static let releasesAPI = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=30")!
    public static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!
    /// Automatic checks happen at most this often.
    public static let interval: TimeInterval = 20 * 60 * 60

    /// Reads GitHub's release JSON. Links must point into this repository's
    /// releases; anything else is dropped rather than offered to the owner.
    public static func parse(_ data: Data, kind: ReleaseKind = .macOS) -> ReleaseInfo? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
              let tag = object["tag_name"] as? String, let version = kind.version(tag: tag) else { return nil }
        let page = (object["html_url"] as? String).flatMap(URL.init(string:)).flatMap { isOurs($0) ? $0 : nil } ?? kind.page
        let download = (object["assets"] as? [[String: Any]] ?? [])
            .compactMap { ($0["browser_download_url"] as? String).flatMap(URL.init(string:)) }
            .first { kind.fileExtensions.contains($0.pathExtension.lowercased()) && isOurs($0) }
        let published = (object["published_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        return ReleaseInfo(version: version, page: page, download: download, publishedAt: published)
    }

    /// The newest release of this kind in GitHub's release list. One without a file to
    /// install from is skipped: there would be nothing for the owner to install.
    public static func newest(_ data: Data, kind: ReleaseKind = .macOS) -> ReleaseInfo? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        return list.compactMap { item -> ReleaseInfo? in
            guard let object = item as? [String: Any],
                  let one = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            return parse(one, kind: kind)
        }
        .filter { $0.download != nil }
        .max { isNewer($1.version, than: $0.version) }
    }

    /// "v0.2.64" and "macos-v0.2.64" are macOS releases; "windows-v…" or any other
    /// prefix belongs to another platform.
    static func macVersion(tag: String) -> String? { ReleaseKind.macOS.version(tag: tag) }

    /// "0.2.60" is newer than "0.2.58"; anything unreadable is never newer.
    public static func isNewer(_ remote: String, than local: String) -> Bool {
        guard let a = components(remote), let b = components(local) else { return false }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    public static func isDue(lastChecked: Date?, now: Date = .now) -> Bool {
        guard let lastChecked else { return true }
        return now.timeIntervalSince(lastChecked) >= interval || now < lastChecked
    }

    /// One unauthenticated request to GitHub's public API; no identifying data is attached.
    public static func fetchLatest(of kind: ReleaseKind = .macOS, timeout: TimeInterval = 10) async throws -> ReleaseInfo {
        #if os(Windows)
        // FoundationNetworking ends the program when Windows cannot name this folder, as with
        // a profile kept on a network share that is offline. A look for updates may just fail.
        guard !FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).isEmpty else { throw URLError(.cannotOpenFile) }
        #endif
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        return try await latest(of: kind, timeout: timeout) { try await session.data(for: $0) }
    }

    /// `send` carries the request, so a test can answer in GitHub's place.
    static func latest(of kind: ReleaseKind, timeout: TimeInterval,
                       send: (URLRequest) async throws -> (Data, URLResponse)) async throws -> ReleaseInfo {
        var request = URLRequest(url: releasesAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AIROOM-Native", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await send(request)
        guard let answer = response as? HTTPURLResponse else { throw UpdateCheckError.unusable }
        if let limit = GitHubRequestLimit(answer, body: data, now: .now) { throw UpdateCheckError.limited(until: limit.until) }
        guard answer.statusCode == 200, let release = newest(data, kind: kind) else { throw UpdateCheckError.unusable }
        return release
    }

    static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.count <= 4, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }
    }

    static func isOurs(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com"
            && [repository, formerRepository].contains { url.path.hasPrefix("/\($0)/releases/") }
    }
}
