import Foundation

// Compiled only in the throwaway Windows candidate by windows535.py.
package enum DeskCrashProbe535 {
    package static func run() throws {
        let env = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2,
              let token = env["QA535_MARKER"], UUID(uuidString: token) != nil,
              let privatePath = env["QA535_PRIVATE"], let targetPath = env["QA535_TARGET"],
              let point = env["QA535_CASE"] else { throw CocoaError(.fileReadNoPermission) }
        let root = URL(fileURLWithPath: privatePath, isDirectory: true)
        let target = URL(fileURLWithPath: targetPath, isDirectory: true)
        for dir in [root, target] {
            guard try Data(contentsOf: dir.appendingPathComponent("535.guard")) == Data(token.utf8) else {
                throw CocoaError(.fileReadNoPermission)
            }
        }
        let journal = root.appendingPathComponent("live/write-back.json")
        let transaction = DeskRecovery(folder: target, journal: journal, targets: [:])
        if CommandLine.arguments[1] == "publish" {
            let paths = ["previous.txt", "nested/payload.bin"]
            let edits: [WorkspaceDirectory.Edit] = paths.enumerated().map { index, name in
                .init(path: name, before: root.appendingPathComponent("before-\(index)"),
                      after: point == "held" && index == 1 ? nil : root.appendingPathComponent("after-\(index)"))
            }
            let record = try transaction.prepare(edits, preservePermissions: true) { _, _ in [:] }
            try transaction.apply(record) {
                if point == "rollback" { throw CocoaError(.fileWriteUnknown) }
            }
            throw CocoaError(.fileWriteUnknown)
        }
        guard CommandLine.arguments[1] == "recover" else { throw CocoaError(.fileReadNoPermission) }
        do {
            let result = try transaction.recover { item in
                let archived = root.appendingPathComponent("local-trash").appendingPathComponent(item.lastPathComponent)
                try FileManager.default.moveItem(at: item, to: archived)
                return archived
            }
            guard result.remainingSnapshots.isEmpty, result.trashedSnapshots.count == 2,
                  !FileManager.default.fileExists(atPath: journal.path) else { throw CocoaError(.fileReadCorruptFile) }
            print("recovered-535")
        } catch WorkspaceError.recoveryRequired(let path) {
            print("preserved-535 " + path)
        }
    }
}
