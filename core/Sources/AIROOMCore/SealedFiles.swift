import Foundation

/// Files only this device can open: sealed with the device key and put in place in one step.
struct SealedFiles {
    private static let magic = Data("AIROOM1\n".utf8)
    let protector: any StateProtector
    let publish: @Sendable (URL, URL) throws -> Void
    let setPermissions: @Sendable (URL) throws -> Void

    func open(_ data: Data) throws -> Data {
        guard data.starts(with: Self.magic) else { throw StateProtectionError.invalidCiphertext }
        return try protector.open(Data(data.dropFirst(Self.magic.count)))
    }

    func seal(_ data: Data) throws -> Data { Self.magic + (try protector.seal(data)) }

    func openState(_ data: Data) throws -> SavedState { try JSONDecoder().decode(SavedState.self, from: open(data)) }
    func seal(_ state: SavedState) throws -> Data { try seal(JSONEncoder().encode(state)) }

    /// Permission errors must happen before the old record is replaced. A failed
    /// save tells callers (notably project deletion) to keep using that record.
    func write(_ data: Data, to file: URL) throws {
        let fm = FileManager.default
        let staging = file.deletingLastPathComponent().appendingPathComponent(".write-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent(file.lastPathComponent)
        try data.write(to: temporary, options: .withoutOverwriting)
        try setPermissions(temporary)
        try publish(temporary, file)
    }
}
