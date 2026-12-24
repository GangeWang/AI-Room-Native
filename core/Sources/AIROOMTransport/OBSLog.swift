#if canImport(os)
import os
#endif

/// Request names and outcomes only (never settings, text or the password), for
/// `log show --predicate 'subsystem == "dev.airoom.native" AND category == "obs"'`.
public enum OBSLog {
    #if canImport(os)
    static let logger = Logger(subsystem: "dev.airoom.native", category: "obs")
    public static func note(_ message: String) { logger.notice("\(message, privacy: .public)") }
    #else
    public static func note(_ message: String) {}
    #endif
}
