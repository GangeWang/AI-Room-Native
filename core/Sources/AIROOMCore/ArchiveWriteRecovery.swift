import AIROOMFiles
import Foundation

/// The archive's material lock must cover registration, publication and
/// retirement. Only a later opener holding that same lock can consume a
/// receipt. A name or recognizable encrypted bytes alone prove nothing.
struct ArchiveWriteRecovery {
    fileprivate typealias Disk = ArchiveStagingFiles
    fileprivate typealias Identity = Disk.Identity

    /// No path from a receipt is used as a file name.
    enum Output: Codable {
        case state
        case attachment(UUID)
        case backup(UUID, creation: Date? = nil)

        func parent(_ root: URL) -> URL {
            switch self {
            case .state: root
            case .attachment: root.appendingPathComponent("attachments", isDirectory: true)
            case .backup: root.appendingPathComponent("backups", isDirectory: true)
            }
        }

        var name: String {
            switch self {
            case .state: "state.aesgcm"
            case .attachment(let id): "\(id.uuidString).aesgcm"
            case .backup(let id, _): ".backup-\(id.uuidString)"
            }
        }

        var isTemporary: Bool {
            if case .backup = self { return true }
            return false
        }

        var plannedCreation: Date? {
            if case .backup(_, let time) = self { return time }
            return nil
        }
    }

    private static let header = Data("AIROOM-private-receipt\n".utf8)
    private static let domain = Data("AIROOM-private-archive-write-v1\n".utf8)
    private static let writer = ".airoom-writer-"
    private static let copy = ".airoom-copy-"
    private static var uncertain: CocoaError { CocoaError(.fileReadUnknown) }

    let root: URL
    let protector: any StateProtector

    fileprivate struct Stage: Codable {
        let token: UUID
        let directory: Identity
    }

    fileprivate struct Record: Codable {
        let writer: UUID
        let root, parent: Identity
        let stage: Stage?
        let output: Output
        let item: Identity
        let digest: Data

        var marker: String { (stage == nil ? copy : ArchiveWriteRecovery.writer) + writer.uuidString }
    }

    private struct Receipt: Codable {
        let record: Record
        let identity: Identity
    }

    /// The live writer can still clean up what it made when its device key
    /// becomes unavailable. Only a completed receipt survives a restart.
    struct Ticket {
        fileprivate let owner: ArchiveWriteRecovery
        fileprivate let record: Record
        fileprivate let proof: (identity: Identity, bytes: Data)?

        func finish(superseded: Bool = false) {
            guard superseded || (try? owner.clean(record, reopening: false)) == true,
                  let proof, (try? Disk.identity(owner.root, directory: true)) == record.root else { return }
            let marker = owner.root.appendingPathComponent(record.marker)
            _ = try? Disk.inspect(marker, deleting: true) { id, read in
                guard id == proof.identity, try read() == proof.bytes else { return false }
                return try read().isEmpty
            }
        }
    }

    /// The caller supplies the exact stage it just created. Leave the file
    /// unclaimed if the directory or payload is not independently identifiable.
    func track(_ output: Output, stage: UUID? = nil, expected: Data? = nil) -> Ticket? {
        do {
            let base = output.parent(root)
            let rootID = try Disk.identity(root, directory: true)
            let parentID = try Disk.identity(base, directory: true)
            var directory = base, folder: Stage?
            if let stage {
                directory = base.appendingPathComponent(".write-\(stage)", isDirectory: true)
                folder = Stage(token: stage, directory: try Disk.identity(directory, directory: true))
            } else if !output.isTemporary { return nil }
            let item = directory.appendingPathComponent(output.name)
            let digest: Data, fileID: Identity
            if let expected {
                fileID = try Disk.identity(item, directory: false)
                digest = ContentHash.sha256(expected)
            } else {
                var hash = Data()
                fileID = try Disk.inspect(item, deleting: false) { _, read in
                    hash = try fingerprint(read)
                    return false
                }
                digest = hash
            }
            let record = Record(writer: UUID(), root: rootID, parent: parentID, stage: folder,
                                output: output, item: fileID, digest: digest)
            var bytes = Data()
            let proof = try? Disk.createReceipt(at: root.appendingPathComponent(record.marker)) { identity in
                let receipt = Receipt(record: record, identity: identity)
                bytes = Self.header + (try protector.seal(Self.domain + JSONEncoder().encode(receipt)))
                return bytes
            }
            return Ticket(owner: self, record: record, proof: proof.map { ($0, bytes) })
        } catch { return nil }
    }

    /// A backup draft can replace a temporary copy. Inspect its write stage
    /// first, so a stop immediately after the rename can be recognized.
    func reopen() {
        guard let children = try? TransactionFiles().children(of: root) else { return }
        for prefix in [Self.writer, Self.copy] {
            for url in children {
                let name = url.lastPathComponent
                guard name.hasPrefix(prefix), let id = UUID(uuidString: String(name.dropFirst(prefix.count))),
                      name == prefix + id.uuidString else { continue }
                _ = try? Disk.inspect(url, deleting: true) { identity, read in
                    let bytes = try read()
                    guard bytes.starts(with: Self.header), try read().isEmpty else { return false }
                    let plain = try protector.open(Data(bytes.dropFirst(Self.header.count)))
                    guard plain.starts(with: Self.domain) else { return false }
                    let receipt = try JSONDecoder().decode(Receipt.self, from: plain.dropFirst(Self.domain.count))
                    guard receipt.identity == identity, receipt.record.writer == id,
                          receipt.record.marker == name else { return false }
                    return try clean(receipt.record, reopening: true)
                }
            }
        }
    }

    private func fingerprint(_ read: () throws -> Data) throws -> Data {
        let hash = ContentHash.sha256Stream()
        while true {
            let data = try read()
            if data.isEmpty { return hash.finalize() }
            hash.update(data)
        }
    }

    private func discard(_ item: URL, matching record: Record, plannedCreation: Date? = nil) throws {
        try Disk.inspect(item, deleting: true) { identity, read in
            guard identity.matches(record.item, settingCreationTo: plannedCreation),
                  try fingerprint(read) == record.digest else { throw Self.uncertain }
            return true
        }
    }

    private func clean(_ record: Record, reopening: Bool) throws -> Bool {
        let base = record.output.parent(root)
        guard try Disk.identity(root, directory: true) == record.root,
              try Disk.identity(base, directory: true) == record.parent else { return false }
        let target = base.appendingPathComponent(record.output.name)
        let disk = TransactionFiles()
        guard let stage = record.stage else {
            guard record.output.isTemporary else { return false }
            if try disk.entry(at: target) != nil {
                try discard(target, matching: record, plannedCreation: record.output.plannedCreation)
            }
            return true
        }

        let directory = base.appendingPathComponent(".write-\(stage.token)", isDirectory: true)
        guard try disk.entry(at: directory) != nil else { return true }
        guard try Disk.identity(directory, directory: true) == stage.directory else { return false }
        let entries = try disk.children(of: directory)
        if entries.isEmpty {
            // Publication can move a draft onto a .backup- slot. No other
            // publication destination may ever be a cleanup target.
            if reopening, record.output.isTemporary, try disk.entry(at: target) != nil {
                try discard(target, matching: record, plannedCreation: record.output.plannedCreation)
            }
        } else {
            guard entries.count == 1, entries[0].lastPathComponent == record.output.name else { return false }
            try discard(directory.appendingPathComponent(record.output.name), matching: record)
        }
        try Disk.removeEmptyDirectory(directory, matching: stage.directory)
        return true
    }
}
