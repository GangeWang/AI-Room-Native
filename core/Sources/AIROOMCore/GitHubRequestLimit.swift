import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// GitHub turning an address away because it asked too often, read from its answer:
/// https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
struct GitHubRequestLimit: Equatable {
    /// When GitHub takes requests again. Nil when it named no time that can be right.
    let until: Date?

    /// Nil when the answer is not about a limit. GitHub answers other refusals with 403
    /// too, so for that one a header has to say so.
    init?(_ answer: HTTPURLResponse, now: Date) {
        func header(_ name: String) -> String? { answer.value(forHTTPHeaderField: name)?.trimmingCharacters(in: .whitespaces) }
        let wait = header("Retry-After"), isUsedUp = header("X-RateLimit-Remaining").flatMap { Int($0) } == 0
        guard answer.statusCode == 429 || answer.statusCode == 403 && (wait != nil || isUsedUp) else { return nil }
        let reset = isUsedUp ? header("X-RateLimit-Reset").flatMap { Int($0) } : nil
        // The hourly allowance and the limit on bursts can hold together: only the later time helps.
        // One that has passed is a mistake. So is one a day off, which a time of day could not tell either.
        until = [wait.flatMap { Self.time(after: $0, now: now) }, reset.map { Date(timeIntervalSince1970: Double($0)) }]
            .compactMap { $0 }.filter { $0 > now && $0 < now.addingTimeInterval(24 * 60 * 60) }.max()
    }

    /// GitHub sends seconds. HTTP also allows a date, which something in between may send.
    private static func time(after wait: String, now: Date) -> Date? {
        if let seconds = Int(wait) { return now.addingTimeInterval(Double(seconds)) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: wait)
    }
}
