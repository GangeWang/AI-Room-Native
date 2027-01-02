import Foundation

/// Receipts for originals, independent of the single new-file preparation.
/// A transaction can hold several deletions and be midway through an exchange.
/// No directory or filename supplied by a receipt is used to find an original.
struct OriginalRetention {
    struct Proof: Codable, Equatable {
        let id: WindowsFileID
        let created, modified: Int64
        var attributes: UInt32
        let access: Data?
        let streams: [Data: Data]
    }

    struct Receipt: Codable, Equatable {
        let transaction: UUID
        let slot: String
        let token: UUID
        let original: Proof
        let installed: WindowsFileID?
        let besideTarget: Bool

        var name: String { (besideTarget ? ".airoom-" : ".airoom-retained-") + token.uuidString }
        var record: String { "retaining-\(token.uuidString).json" }
    }

    struct Item {
        let receipt: Receipt
        let path: String
        let snapshot: URL
        let replacement: URL?

        func location(for target: URL) -> URL {
            let base = receipt.besideTarget ? target : snapshot
            return base.deletingLastPathComponent().appendingPathComponent(receipt.name, isDirectory: false)
        }
    }

    let directory: URL
    let identity: TransactionFiles.Entry
    let transaction: UUID
    let destinations: [String: String]
    let files: TransactionFiles
    let digest: WorkspacePreparation.StreamDigest?

    private static func records(in directory: URL, files: TransactionFiles) throws -> [URL] {
        try files.children(of: directory).filter { $0.lastPathComponent.hasPrefix("retaining-") }
    }

    static func requireClear(in directory: URL, files: TransactionFiles) throws {
        guard let entry = try files.entry(at: directory) else { return } // already archived
        guard entry.kind == .directory else { throw WorkspaceFileError.unsafeFile(directory.path) }
        if let record = try records(in: directory, files: files).first {
            throw WorkspaceFileError.recoveryRequired(record.path)
        }
    }

    private func item(_ receipt: Receipt) throws -> Item {
        let slot = receipt.slot, parts = slot.split(separator: "-", omittingEmptySubsequences: false)
        guard receipt.transaction == transaction, let path = destinations[slot],
              parts.count == 2, ["before", "after"].contains(String(parts[0])),
              let index = Int(parts[1]), index >= 0, String(index) == parts[1],
              path.split(separator: "/").last?.lowercased() != receipt.name.lowercased() else {
            throw WorkspaceFileError.recoveryRequired(directory.path)
        }
        _ = try WorkspaceRoot.pathComponents(path)
        let other = (parts[0] == "before" ? "after-" : "before-") + String(index)
        let replacement: URL?
        if let installed = receipt.installed {
            guard receipt.besideTarget, installed != receipt.original.id,
                  installed.volume == receipt.original.id.volume,
                  destinations[other]?.utf8.elementsEqual(path.utf8) == true else {
                throw WorkspaceFileError.recoveryRequired(directory.path)
            }
            replacement = directory.appendingPathComponent(other)
        } else {
            guard parts[0] == "before", destinations[other] == nil,
                  receipt.besideTarget == (receipt.original.id.volume != identity.volume) else {
                throw WorkspaceFileError.recoveryRequired(directory.path)
            }
            replacement = nil
        }
        return Item(receipt: receipt, path: path, snapshot: directory.appendingPathComponent(slot), replacement: replacement)
    }

    private func read(_ record: URL) throws -> Item {
        guard try files.entry(at: directory) == identity, try files.entry(at: record)?.kind == .regular,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: WorkspaceRoot.readRegularFile(record).data),
              receipt.record == record.lastPathComponent else {
            throw WorkspaceFileError.recoveryRequired(record.path)
        }
        return try item(receipt)
    }

    func pending() throws -> [Item] {
        guard try files.entry(at: directory) == identity else { throw WorkspaceFileError.unsafeFile(directory.path) }
        let items = try Self.records(in: directory, files: files).map(read)
        guard Set(items.map(\.path)).count == items.count else {
            throw WorkspaceFileError.recoveryRequired(directory.path)
        }
        return items
    }

    /// Publish the proof before either rename. A partial staging file never
    /// authorizes touching a sibling, and the original has not moved yet.
    func begin(_ original: Proof, path: String, snapshot: URL, installed: WindowsFileID? = nil) throws -> Item {
        let receipt = Receipt(transaction: transaction, slot: snapshot.lastPathComponent, token: UUID(),
                              original: original, installed: installed,
                              besideTarget: installed != nil || original.id.volume != identity.volume)
        let item = try item(receipt)
        guard try files.entry(at: directory) == identity, path.utf8.elementsEqual(item.path.utf8),
              snapshot.path.utf8.elementsEqual(item.snapshot.path.utf8) else {
            throw WorkspaceFileError.unsafeFile(path)
        }
        let staging = directory.appendingPathComponent("receipt-\(UUID())")
        try files.writeNew(JSONEncoder().encode(receipt), to: staging)
        defer { try? files.unlinkIfPresent(staging) }
        try FilePublication.publish(staging, to: directory.appendingPathComponent(receipt.record))
        return item
    }

    func requireActive(_ item: Item) throws {
        let record = directory.appendingPathComponent(item.receipt.record)
        guard try read(record).receipt == item.receipt else { throw WorkspaceFileError.recoveryRequired(record.path) }
    }

    func finish(_ item: Item) throws {
        try requireActive(item)
        try files.unlinkIfPresent(directory.appendingPathComponent(item.receipt.record))
    }
}
