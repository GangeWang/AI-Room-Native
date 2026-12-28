#if os(Windows)
import AIROOMFiles
import Foundation

/// The owner runs the script after the host replies. Keep the process's
/// default login folder pinned for that entire lifetime.
enum WindowsLoginScript {
    private static let shared = WindowsPrivateFiles(retaining: LoginScript.defaultFolder)

    static func write(_ file: LoginFile, in folder: URL, request: UUID = UUID(),
                      files: WindowsPrivateFiles = shared) throws -> URL {
        try files.write(Data(file.contents.utf8), named: file.name, in: folder, request: request)
    }
}
#endif
