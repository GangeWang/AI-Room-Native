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

        var anchor: PreparationAnchor? = nil
        var isReservation: Bool { volume == nil && number == nil && upper == nil && anchor == nil }
        var name: String { ".airoom-\(token.uuidString)" }

        func matches(_ entry: TransactionFiles.Entry) -> Bool {
            entry.kind == .regular && entry.volume == volume && entry.number == number && entry.upperNumber == upper
        }
    }

    let directory: URL
    let identity: TransactionFiles.Entry
    let originals: OriginalRetention
    private let id: UUID
    private let destinations: [String: String]
    private let files: TransactionFiles
    private let onCreate: ((String) throws -> Void)?
    private let receipt: URL
    private var preserved: URL { directory.appendingPathComponent("preserved.json") }

    public typealias StreamDigest = (_ read: (_ consume: (Data) -> Void) throws -> Void) throws -> Data

    public init(directory: URL, transaction: UUID, destinations: [String: String],
                files: TransactionFiles = TransactionFiles(), digest: StreamDigest? = nil,
                onCreate: ((String) throws -> Void)? = nil) throws {
        guard directory.lastPathComponent == "transaction-\(transaction.uuidString)",
              let entry = try files.entry(at: directory), entry.kind == .directory else {
            throw WorkspaceFileError.unsafeFile(directory.path)
        }
        self.directory = directory
        self.identity = entry
        self.id = transaction
        self.destinations = destinations
        self.files = files
        self.originals = OriginalRetention(directory: directory, identity: entry, transaction: transaction,
                                          destinations: destinations, files: files, digest: digest)
        self.onCreate = onCreate
        let standard = directory.appendingPathComponent("preparing.json")
        #if os(macOS)
        // A locked snapshot can still be used for rollback. The receipt must
        // remain writable without unlocking it, even across a restart.
        let fallback = directory.deletingLastPathComponent().appendingPathComponent("preparing-\(transaction).json")
        let hasFallback = try files.entry(at: fallback) != nil
        let hasStandard = try files.entry(at: standard) != nil
        guard !hasFallback || !hasStandard else { throw WorkspaceFileError.recoveryRequired(directory.path) }
        let flags = try directory.resourceValues(forKeys: [.isUserImmutableKey, .isSystemImmutableKey])
        let locked = flags.isUserImmutable == true || flags.isSystemImmutable == true
        receipt = hasFallback || (locked && !hasStandard) ? fallback : standard
        #else
        receipt = standard
        #endif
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
    /// leaves no sibling. The reserved name alone never authorizes removal.
    private func publish<T: Encodable>(_ item: T, to target: URL) throws {
        let staging = target.deletingLastPathComponent().appendingPathComponent("receipt-\(UUID())")
        try files.writeNew(JSONEncoder().encode(item), to: staging)
        defer { try? files.unlinkIfPresent(staging) }
        try FilePublication.publish(staging, to: target)
    }

    func reserve(_ token: UUID, path: String, source: URL) throws {
        try requireClear()
        let slot = source.lastPathComponent
        guard try destination(for: slot).utf8.elementsEqual(path.utf8),
              source.path.utf8.elementsEqual(directory.appendingPathComponent(slot).path.utf8) else {
            throw WorkspaceFileError.unsafeFile(path)
        }
        try publish(Receipt(transaction: id, slot: slot, token: token, volume: nil, number: nil, upper: nil), to: receipt)
    }

    func record(_ token: UUID, file: TransactionFiles.Entry, anchor: PreparationAnchor? = nil) throws {
        guard file.kind == .regular, let item = try pending(), item.receipt.token == token,
              item.receipt.isReservation else { throw WorkspaceFileError.recoveryRequired(receipt.path) }
        try publish(Receipt(transaction: id, slot: item.receipt.slot, token: token, volume: file.volume,
                            number: file.number, upper: file.upperNumber, anchor: anchor), to: receipt)
    }

    func created(_ path: String) throws {
        try onCreate?(path)
    }

    public func validateReceipt() throws {
        _ = try pending()
        #if os(Windows)
        _ = try originals.pending()
        #endif
    }

    /// Never archive the last record of an unresolved original, including
    /// when a damaged snapshot prevents automatic recovery.
    public static func requireNoOriginals(in directory: URL, files: TransactionFiles = TransactionFiles()) throws {
        try OriginalRetention.requireClear(in: directory, files: files)
    }

    public func requireNoOriginals() throws {
        guard try files.entry(at: directory) == identity else { throw WorkspaceFileError.unsafeFile(directory.path) }
        try Self.requireNoOriginals(in: directory, files: files)
    }

    func pending() throws -> (receipt: Receipt, path: String, source: URL)? {
        guard try files.entry(at: directory) == identity else { throw WorkspaceFileError.unsafeFile(directory.path) }
        guard let entry = try files.entry(at: receipt) else { return nil }
        guard entry.kind == .regular,
              let item = try? JSONDecoder().decode(Receipt.self, from: WorkspaceRoot.readRegularFile(receipt).data),
              item.transaction == id,
              item.isReservation || (item.volume != nil && item.number != nil && item.upper != nil) else {
            throw WorkspaceFileError.recoveryRequired(receipt.path)
        }
        let path = try destination(for: item.slot)
        guard path.split(separator: "/").last?.lowercased() != item.name.lowercased() else {
            throw WorkspaceFileError.unsafeFile(path)
        }
        return (item, path, directory.appendingPathComponent(item.slot))
    }

    // A retained name is informational only. Keep it with the transaction
    // across a failed rollback or another interruption, never as a cleanup permit.
    private func previous() throws -> [Receipt] {
        guard let entry = try files.entry(at: preserved) else { return [] }
        guard entry.kind == .regular,
              let items = try? JSONDecoder().decode([Receipt].self, from: WorkspaceRoot.readRegularFile(preserved).data),
              items.allSatisfy({ $0.transaction == id && $0.isReservation }) else {
            throw WorkspaceFileError.recoveryRequired(preserved.path)
        }
        return items
    }

    func preserve(_ item: Receipt) throws {
        guard item.isReservation, item.transaction == id, try pending()?.receipt.token == item.token else {
            throw WorkspaceFileError.recoveryRequired(receipt.path)
        }
        var items = try previous()
        guard !items.contains(where: { $0.token == item.token }) else { return }
        items.append(item)
        try publish(items, to: preserved)
    }

    public func retainedPaths(in root: URL) throws -> [URL] {
        try previous().map { item in
            root.appendingPathComponent(try destination(for: item.slot), isDirectory: false)
                .deletingLastPathComponent().appendingPathComponent(item.name, isDirectory: false)
        }
    }

    /// Retire only the matching receipt after removal, absence or explicit preservation.
    func finish(_ token: UUID) throws {
        guard let item = try pending(), item.receipt.token == token else {
            throw WorkspaceFileError.recoveryRequired(receipt.path)
        }
        try files.unlinkIfPresent(receipt)
    }
}
