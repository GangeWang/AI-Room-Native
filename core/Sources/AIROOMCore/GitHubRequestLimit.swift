import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// GitHub turning an address away because it asked too often, read from its answer:
/// https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
struct GitHubRequestLimit: Equatable {
    /// When GitHub takes requests again. Nil when it named no time that can be right, or one a day or more away.
    let until: Date?

    /// Nil when the answer is not about a limit. GitHub answers other refusals with 403
    /// too, so for that one a header or the message has to say so.
    init?(_ answer: HTTPURLResponse, body: Data, now: Date) {
        func header(_ name: String) -> String? { answer.value(forHTTPHeaderField: name)?.trimmingCharacters(in: .whitespaces) }
        let wait = header("Retry-After"), isUsedUp = header("X-RateLimit-Remaining").flatMap { Int($0) } == 0
        guard answer.statusCode == 429 || answer.statusCode == 403 && (wait != nil || isUsedUp || Self.isNamed(in: body)) else { return nil }
        // A moment GitHub names is by GitHub's clock. This computer's may be wrong, and it is the one the owner reads.
        let ahead = header("Date").flatMap(Self.date)?.timeIntervalSince(now) ?? 0
        let retry = wait.flatMap { wait in
            Int(wait).map { now.addingTimeInterval(Double($0)) } ?? Self.date(wait)?.addingTimeInterval(-ahead)
        }
        let reset = isUsedUp ? header("X-RateLimit-Reset").flatMap { Int($0) } : nil
        // The hourly allowance and the limit on bursts can hold together: only the later time helps.
        // Both are reckoned as dates: seconds since 1970 would round off a fraction that decides whether one has passed.
        // One that has passed is a mistake. A later time a day or more away is not named, but it still
        // holds: the earlier one in its place would invite a try that is turned away again.
        let latest = [retry, reset.map { Date(timeIntervalSince1970: Double($0)).addingTimeInterval(-ahead) }].compactMap { $0 }.filter { $0 > now }.max()
        until = latest.flatMap { $0 < now.addingTimeInterval(24 * 60 * 60) ? $0 : nil }
    }

    /// The limit on bursts may come without any header: then only GitHub's message tells it from another refusal.
    private static func isNamed(in body: Data) -> Bool {
        let answer = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        return (answer?["message"] as? String)?.lowercased().contains("rate limit") == true
    }

    /// The form of a date in a header. GitHub sends Retry-After in seconds, but HTTP also
    /// allows a date there, which something in between may send.
    private static func date(_ text: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: text)
    }
}
