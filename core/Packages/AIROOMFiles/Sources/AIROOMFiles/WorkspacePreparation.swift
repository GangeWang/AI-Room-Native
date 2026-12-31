import Foundation

/// A journal can be interrupted while installing a frozen version. The receipt
/// names a slot in the verified transaction, never a caller-provided directory.
/// At most one sibling can be live: refuse to overwrite unconsumed evidence.
public final class WorkspacePreparation {
    struct Receipt: Codable {
        let transaction: UUID
        let slot: String
        let token: UUID
        let volume: UInt64?
        let number: UInt64?
        let upper: UInt64?

        var name: String { ".airoom-\(token.uuidString)" }

        func matches(_ entry: TransactionFiles.Entry) -> Bool {
            entry.kind == .regular && entry.volume == volume && entry.number == number && entry.upperNumber == upper
        }
    }

    let directory: URL
    let identity: TransactionFiles.Entry
    private let id: UUID
    private let destinations: [String: String]
    private let files: TransactionFiles
    private let onCreate: ((String) throws -> Void)?
    private var receipt: URL { directory.appendingPathComponent("preparing.json") }

    public init(directory: URL, transaction: UUID, destinations: [String: String],
                files: TransactionFiles = TransactionFiles(), onCreate: ((String) throws -> Void)? = nil) throws {
        guard directory.lastPathComponent == "transaction-\(transaction.uuidString)",
              let entry = try files.entry(at: directory), entry.kind == .directory else {
            throw WorkspaceFileError.unsafeFile(directory.path)
        }
        self.directory = directory
        self.identity = entry
        self.id = transaction
        self.destinations = destinations
        self.files = files
        self.onCreate = onCreate
    }

    private func destination(for slot: String) throws -> String {
        guard let path = destinations[slot], let dash = slot.firstIndex(of: "-"),
              ["before", "after"].contains(String(slot[..<dash])),
              let index = Int(slot[slot.index(after: dash)...]), index >= 0 else {
            throw WorkspaceFileError.recoveryRequired(receipt.path)
        }
        _ = try WorkspaceRoot.pathComponents(path)
        return path
    }

    public func requireClear() throws {
        guard try files.entry(at: directory) == identity, try files.entry(at: receipt) == nil else {
            throw WorkspaceFileError.recoveryRequired(receipt.path)
        }
    }

    /// Publish complete records only. A stop before the exclusive create
    /// leaves no sibling. Until the handle has been identified, a file at
    /// the intended name is a conflict, never proof that it belongs to us.
    private func publish(_ item: Receipt) throws {
        let staging = directory.appendingPathComponent("receipt-\(UUID())")
        try files.writeNew(JSONEncoder().encode(item), to: staging)
        defer { try? files.unlinkIfPresent(staging) }
        try FilePublication.publish(staging, to: receipt)
    }

    func reserve(_ token: UUID, path: String, source: URL) throws {
        try requireClear()
        let slot = source.lastPathComponent
        guard try destination(for: slot).utf8.elementsEqual(path.utf8),
              source.path.utf8.elementsEqual(directory.appendingPathComponent(slot).path.utf8) else {
            throw WorkspaceFileError.unsafeFile(path)
        }
        try publish(Receipt(transaction: id, slot: slot, token: token, volume: nil, number: nil, upper: nil))
    }

    func record(_ token: UUID, file: TransactionFiles.Entry) throws {
        guard file.kind == .regular, let item = try pending(), item.receipt.token == token,
              item.receipt.volume == nil else { throw WorkspaceFileError.recoveryRequired(receipt.path) }
        try publish(Receipt(transaction: id, slot: item.receipt.slot, token: token, volume: file.volume,
                            number: file.number, upper: file.upperNumber))
    }

    func created(_ path: String) throws {
        try onCreate?(path)
    }

    public func validateReceipt() throws {
        _ = try pending()
    }

    func pending() throws -> (receipt: Receipt, path: String, source: URL)? {
        guard try files.entry(at: directory) == identity else { throw WorkspaceFileError.unsafeFile(directory.path) }
        guard let entry = try files.entry(at: receipt) else { return nil }
        guard entry.kind == .regular,
              let item = try? JSONDecoder().decode(Receipt.self, from: WorkspaceRoot.readRegularFile(receipt).data),
              item.transaction == id else { throw WorkspaceFileError.recoveryRequired(receipt.path) }
        let path = try destination(for: item.slot)
        guard path.split(separator: "/").last?.lowercased() != item.name.lowercased() else {
            throw WorkspaceFileError.unsafeFile(path)
        }
        return (item, path, directory.appendingPathComponent(item.slot))
    }

    /// Only a verified removal or an already absent preparation consumes its receipt.
    func finish(_ token: UUID) throws {
        guard let item = try pending(), item.receipt.token == token else {
            throw WorkspaceFileError.recoveryRequired(receipt.path)
        }
        try files.unlinkIfPresent(receipt)
    }
}
