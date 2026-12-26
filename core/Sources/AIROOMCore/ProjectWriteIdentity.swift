import AIROOMFiles
import Foundation

/// Only the operations needed to locate and identify an interrupted write.
protocol ProjectWriteFiles {
    func entry(at url: URL) throws -> TransactionFiles.Entry?
    func children(of directory: URL) throws -> [URL]
}

extension TransactionFiles: ProjectWriteFiles {}

/// Bind acceptance to the round and directory, not merely the path it occupied.
struct ProjectWriteIdentity: Codable, Equatable {
    let round: UUID
    private let volume: UInt64
    private let number: UInt64
    private let upper: UInt64
    private let birthSeconds: Int?
    private let birthNanoseconds: Int?
    private let volumeUUID: String?

    init(_ folder: URL, round: UUID, files: any ProjectWriteFiles = TransactionFiles()) throws {
        guard let entry = try files.entry(at: folder), entry.kind == .directory else {
            throw WorkspaceError.unsafeFile(folder.path)
        }
        self.round = round
        volume = entry.volume
        number = entry.number
        upper = entry.upperNumber
        let birth = try? DirectoryIdentity.read(folder)
        birthSeconds = birth?.birthSeconds
        birthNanoseconds = birth?.birthNanoseconds
        #if os(macOS)
        volumeUUID = try? folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        #else
        volumeUUID = nil
        #endif
    }

    func validate(_ folder: URL, journal: URL, files: any ProjectWriteFiles = TransactionFiles()) throws {
        guard journal.deletingLastPathComponent().lastPathComponent == round.uuidString,
              try matches(Self(folder, round: round, files: files)) else { throw WorkspaceError.unsafeFile(folder.path) }
    }

    private func matches(_ current: Self) -> Bool {
        guard number == current.number, upper == current.upper else { return false }
        // macOS may reuse a mount number for another disk. Check the persistent volume
        // identifier when the journal has one, even if the mount number didn't change.
        if let volumeUUID, volumeUUID != current.volumeUUID { return false }
        guard let birthSeconds, let birthNanoseconds, birthSeconds != 0 || birthNanoseconds != 0 else {
            return volume == current.volume
        }
        guard birthSeconds == current.birthSeconds, birthNanoseconds == current.birthNanoseconds else { return false }
        #if os(Windows)
        // Windows records the volume serial number, not a transient POSIX device number.
        return volume == current.volume
        #else
        // Older records lack a volume UUID. An inode and its birth time survive remounting.
        return true
        #endif
    }
}
