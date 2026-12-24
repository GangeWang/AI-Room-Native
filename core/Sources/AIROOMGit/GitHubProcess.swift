import Foundation

/// Locate and configure the host tool. The caller chooses the exact command,
/// verifies the repository and interprets the result.
package enum GitHubProcess {
    package static let searchPaths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]

    package static func find() -> URL? {
        searchPaths.map { URL(fileURLWithPath: $0) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    package static func runner(_ executable: URL) -> GitProcessRunner {
        GitProcessRunner(executable: executable, timeout: 90,
                         passing: GitProcessRunner.passedEnvironment + ["SSH_AUTH_SOCK"],
                         extraEnvironment: ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"])
    }
}
