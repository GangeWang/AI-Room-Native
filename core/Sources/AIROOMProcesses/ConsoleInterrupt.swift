#if os(Windows)
import Foundation
import WinSDK

/// Ctrl+C for a child with a hidden console of its own. Windows has no signal
/// that a program can clean up after, except through the console.
enum ConsoleInterrupt {
    private static let lock = NSLock()
    /// Set when our own copy of the event has arrived.
    nonisolated(unsafe) private static let arrived = CreateEventW(nil, true, false, nil)

    /// While this process is attached it gets the event as well, and must not end by it.
    private static let absorb: @convention(c) (DWORD) -> WindowsBool = { kind in
        guard kind == DWORD(CTRL_C_EVENT) else { return false }
        if let arrived { SetEvent(arrived) }
        return true
    }

    /// False when nothing was sent, for instance because this process shows its
    /// own output in a console, which it would lose by leaving it.
    static func send(to process: DWORD) -> Bool {
        lock.withLock {
            for name in [STD_OUTPUT_HANDLE, STD_ERROR_HANDLE] {
                if let handle = GetStdHandle(name), handle != INVALID_HANDLE_VALUE, GetFileType(handle) == DWORD(FILE_TYPE_CHAR) { return false }
            }
            guard let arrived else { return false }
            let hadConsole = FreeConsole()
            // DWORD.max is ATTACH_PARENT_PROCESS.
            defer { if hadConsole { AttachConsole(DWORD.max) } }
            guard AttachConsole(process) else { return false }
            defer { FreeConsole() }
            // Windows forgets the handlers when a process changes its console, so
            // this is done every time. Without it the app itself would end here.
            guard SetConsoleCtrlHandler(absorb, true) else { return false }
            ResetEvent(arrived)
            guard GenerateConsoleCtrlEvent(DWORD(CTRL_C_EVENT), 0) else {
                SetConsoleCtrlHandler(absorb, false)
                return false
            }
            // Leave only after our copy came: later, nothing would absorb it.
            // If it does not come, the handler stays.
            if WaitForSingleObject(arrived, 2_000) == WAIT_OBJECT_0 { SetConsoleCtrlHandler(absorb, false) }
            return true
        }
    }
}
#endif
