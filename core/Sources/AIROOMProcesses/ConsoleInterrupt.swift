#if os(Windows)
import Foundation
import WinSDK

/// Ctrl+C for a child with a hidden console of its own. Windows has no signal
/// that a program can clean up after, except through the console.
enum ConsoleInterrupt {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var isInstalled = false

    /// Ours arrives as well while this process is attached, and must not end it.
    private static let ignore: @convention(c) (DWORD) -> WindowsBool = { $0 == DWORD(CTRL_C_EVENT) ? true : false }

    /// False when nothing was sent, for instance because this process shows its
    /// own output in a console, which it would lose by leaving it.
    static func send(to process: DWORD) -> Bool {
        lock.withLock {
            for name in [STD_OUTPUT_HANDLE, STD_ERROR_HANDLE] {
                if let handle = GetStdHandle(name), handle != INVALID_HANDLE_VALUE, GetFileType(handle) == DWORD(FILE_TYPE_CHAR) { return false }
            }
            let hadConsole = FreeConsole()
            // DWORD.max is ATTACH_PARENT_PROCESS.
            defer { if hadConsole { AttachConsole(DWORD.max) } }
            guard AttachConsole(process) else { return false }
            defer { FreeConsole() }
            if !isInstalled { isInstalled = SetConsoleCtrlHandler(ignore, true) }
            guard isInstalled, GenerateConsoleCtrlEvent(DWORD(CTRL_C_EVENT), 0) else { return false }
            // Our own copy of the event is delivered while we are attached.
            Sleep(20)
            return true
        }
    }
}
#endif
