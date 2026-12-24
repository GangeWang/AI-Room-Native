import Foundation

public enum UserDirectories {
    /// Locate the user data directory without creating it. The host chooses the subdirectory.
    public static func applicationSupport() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: false)
    }
}
