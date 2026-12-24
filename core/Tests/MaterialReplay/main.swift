import Foundation

// Each child runs the same production MaterialTransaction in its own process.
// The owner exits inside locked(), deliberately bypassing Swift defer blocks.
enum ProbeError: Error {
    case timeout(String), overlappingWriters, childFailed(String)
}

func waitFor(_ label: String, _ condition: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(15)
    while !condition() {
        if Date() >= deadline { throw ProbeError.timeout(label) }
        Thread.sleep(forTimeInterval: 0.02)
    }
}

func marker(_ root: URL, _ name: String) -> URL { root.appendingPathComponent(name) }

func signal(_ root: URL, _ name: String) throws {
    try Data([1]).write(to: marker(root, name), options: .withoutOverwriting)
}

func seen(_ root: URL, _ name: String) -> Bool {
    FileManager.default.fileExists(atPath: marker(root, name).path)
}

func child(_ role: String, _ root: URL) throws {
    let transaction = MaterialTransaction(root: root)
    if role == "owner" {
        try transaction.locked {
            try signal(root, "locked")
            try waitFor("release") { seen(root, "release") }
            exit(0)
        }
    } else {
        try signal(root, "waiting")
        try transaction.locked { try signal(root, "entered") }
    }
}

func launch(_ role: String, _ root: URL) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = [role, root.path]
    try process.run()
    return process
}

func check() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("material-lock-\(UUID())")
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let owner = try launch("owner", root)
    defer { if owner.isRunning { owner.terminate() } }
    try waitFor("owner") { seen(root, "locked") }
    let waiter = try launch("waiter", root)
    defer { if waiter.isRunning { waiter.terminate() } }
    try waitFor("waiter") { seen(root, "waiting") }
    Thread.sleep(forTimeInterval: 0.5)
    guard owner.isRunning, waiter.isRunning, !seen(root, "entered") else { throw ProbeError.overlappingWriters }
    try signal(root, "release")
    try waitFor("owner exit") { !owner.isRunning }
    try waitFor("handoff") { !waiter.isRunning }
    guard owner.terminationStatus == 0 else { throw ProbeError.childFailed("owner") }
    guard waiter.terminationStatus == 0, seen(root, "entered") else { throw ProbeError.childFailed("waiter") }
    print("LOCK_OK: second writer blocked, then entered after owner exited without cleanup")
}

do {
    if CommandLine.arguments.count == 3 {
        try child(CommandLine.arguments[1], URL(fileURLWithPath: CommandLine.arguments[2]))
    } else {
        try check()
    }
} catch {
    print("LOCK_FAILED: \(error)")
    exit(1)
}
