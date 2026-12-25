import AIROOMCore
import AIROOMHostKit
import AIROOMWindowsStorage
import Foundation
import WinSDK

/// The AI Room core as a program of its own. Its client starts it, writes calls
/// to its input and reads its output (`HostWire`). It opens nothing until asked,
/// and ends by itself when its input ends.

// Stopping a CLI attaches to that program's console, which needs this one gone.
FreeConsole()
WindowsTimeZone.adopt()

let standardOutput = FileHandle.standardOutput
// Not `write(_:)`: that one ends the program when the client is gone, and the last save with it.
let output = HostOutput { try standardOutput.write(contentsOf: $0) }
let version = ProcessInfo.processInfo.environment["AIROOM_VERSION"] ?? "dev"
// Held until the program ends.
var folder: DataFolderLock?

let session = HostSession(output: output, version: version) { request, outlets in
    let root = URL(fileURLWithPath: request.root, isDirectory: true)
    do {
        let lock = try folder ?? DataFolderLock(root: root)
        // Opening now would show an empty workstation while the data still waits in the old folder.
        guard !OldWindowsData.isUnfinished(in: root) else { throw HostError("moveUnfinished") }
        OldWindowsData.tidy(root)
        let store = try LocalStateStore(root: root, protector: DeviceKeyProtector(root: root), exportCrypto: WindowsExportCryptography())
        folder = lock
        return WindowsWorkstation.make(store: store, outlets: outlets)
    } catch DataFolderError.inUse { throw HostError("folderInUse")
    } catch DeviceKeyError.missing { throw HostError("keyMissing")
    } catch DeviceKeyError.conflicting { throw HostError("keyConflict")
    } catch DeviceKeyError.locked(let code) { throw HostError("keyLocked", "\(code)") }
}

OldAppCalls(old: OldWindowsData.ofThisAccount()).add(to: session) { root in
    do { folder = try folder ?? DataFolderLock(root: root) }
    catch DataFolderError.inUse { throw HostError("folderInUse") }
}

let (lines, input) = AsyncStream<Data>.makeStream()
let reader = Thread {
    while let line = readLine() { input.yield(Data(line.utf8)) }
    input.finish()
}
reader.start()

var asked = false
for await line in lines where !session.receive(line) { asked = true; break }
if !asked { session.clientLeft() }
output.close()
exit(0)
