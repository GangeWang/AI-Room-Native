import Foundation

/// Everything needed to move AIROOM to another Mac: the saved state plus every
/// attachment (pictures, avatars, files), decrypted from this Mac's Keychain key.
/// CLI sign-ins and API keys are never part of it.
public struct PortableExport: Codable, Equatable, Sendable {
    public var version: Int
    public var createdAt: Date
    public var state: SavedState
    /// Attachment bytes by attachment id (UUID string).
    public var attachments: [String: Data]

    public init(state: SavedState, attachments: [String: Data], createdAt: Date = .now) {
        version = 1
        self.createdAt = createdAt
        self.state = state
        self.attachments = attachments
    }

    /// The destination has its own OBS outputs and avatar authorizations.
    /// A password export is distinct from encrypted in-place rollback.
    fileprivate var forTransfer: Self {
        #if os(Windows)
        var copy = self
        copy.state.clearStudioAccess()
        return copy
        #else
        return self
        #endif
    }
}

extension SavedState {
    /// Settings that name programs and folders on the Mac that made the export: custom
    /// program paths and the default work folder. An import never keeps them: they
    /// decide which executables AIROOM runs (and, for ZCode, which one is handed the
    /// sign-in), so a file from someone else must not be able to set them.
    public var machineSettings: [String] {
        (Executor.allCases.map { settings.configuredPath(for: $0) } + [settings.workspacePath])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public mutating func clearMachineSettings() {
        for program in Executor.allCases { settings.setPath("", for: program) }
        settings.workspacePath = ""
        // Releases let files past the secret check; only the owner of this Mac grants them.
        settings.releasedFiles = []
        #if os(Windows)
        clearStudioAccess()
        #endif
    }

    #if os(Windows)
    package mutating func clearStudioAccess() {
        liveStage.obs.enabled = false
        liveStage.obs.password = ""
        liveStage.obs.output = .none
        liveStage.vtsEnabled = false
        for index in liveStage.characters.indices { liveStage.characters[index].vtsToken = "" }
    }
    #endif

    /// Folders that topics and projects point at, for the owner to look over before importing.
    public var referencedFolders: [String] {
        var seen = Set<String>()
        return (conversations.map(\.workFolder) + projects.map(\.originalFolder) + projectFlows.map(\.folder))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

public enum PortableExportError: Error, LocalizedError, Equatable {
    case passwordTooShort(Int)
    case notAnExport
    case unsupportedVersion
    case wrongPasswordOrDamaged
    case tooLarge
    case cryptoUnavailable

    public var errorDescription: String? {
        switch self {
        case .passwordTooShort(let n): return "The password needs at least \(n) characters."
        case .notAnExport: return "This file is not an AIROOM export."
        case .unsupportedVersion: return "This export was made by a newer AIROOM. Update AIROOM first."
        case .wrongPasswordOrDamaged: return "Wrong password, or the file is damaged or was altered."
        case .tooLarge: return "The export is too large to open."
        case .cryptoUnavailable: return "Password encryption is unavailable."
        }
    }
}

/// The host supplies the password cipher. Core owns versioning, field sizes
/// and iteration limits. The complete header is authenticated as associated data.
public protocol PortableExportCryptography: Sendable {
    func randomBytes(_ count: Int) throws -> Data
    func encrypt(_ plaintext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data
    func decrypt(_ ciphertext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data
}

/// A platform may also read a payload written by a previous host. This is
/// separate from the cipher. Only authenticated JSON reaches this reader.
/// Return nil for the normal format, throw for a damaged older export.
package protocol EarlierPortableExportReading {
    func earlierExport(from authenticatedJSON: Data) throws -> PortableExport?
}

/// File layout: "AIROOMX1\n" · salt (16 bytes) · PBKDF2 rounds (UInt32, big-endian) · AES-256-GCM box.
/// The key comes from the password with PBKDF2-HMAC-SHA256; the header is authenticated
/// with the payload, so changing the salt or rounds also fails to open.
public enum PortableExportCodec {
    public static let fileExtension = "airoomexport"
    public static let minimumPasswordLength = 8
    public static let defaultRounds: UInt32 = 600_000
    static let roundsRange: ClosedRange<UInt32> = 10_000...10_000_000
    static let magic = Data("AIROOMX1\n".utf8)
    package static let saltLength = 16
    static let maximumBytes = 1024 * 1024 * 1024

    static var headerLength: Int { magic.count + saltLength + 4 }

    /// Whether the data starts like an export (no password needed).
    public static func looksLikeExport(_ data: Data) -> Bool { data.starts(with: magic) }

    public static func seal(_ export: PortableExport, password: String, rounds: UInt32 = defaultRounds,
                            using crypto: any PortableExportCryptography) throws -> Data {
        guard password.count >= minimumPasswordLength else { throw PortableExportError.passwordTooShort(minimumPasswordLength) }
        guard roundsRange.contains(rounds) else { throw PortableExportError.unsupportedVersion }
        // Default date coding, same as the state file, so timestamps come back exactly.
        let plaintext = try JSONEncoder().encode(export.forTransfer)
        let salt = try crypto.randomBytes(saltLength)
        guard salt.count == saltLength else { throw PortableExportError.cryptoUnavailable }
        var header = magic + salt
        withUnsafeBytes(of: rounds.bigEndian) { header.append(contentsOf: $0) }
        return header + (try crypto.encrypt(plaintext, password: password, salt: salt, rounds: rounds, header: header))
    }

    public static func open(_ data: Data, password: String,
                            using crypto: any PortableExportCryptography) throws -> PortableExport {
        guard data.count <= maximumBytes else { throw PortableExportError.tooLarge }
        guard looksLikeExport(data), data.count > headerLength else { throw PortableExportError.notAnExport }
        let bytes = [UInt8](data.prefix(headerLength))
        let salt = Data(bytes[magic.count ..< magic.count + saltLength])
        let rounds = bytes[(magic.count + saltLength)...].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard roundsRange.contains(rounds) else { throw PortableExportError.unsupportedVersion }
        let plaintext = try crypto.decrypt(Data(data.dropFirst(headerLength)), password: password, salt: salt, rounds: rounds,
                                           header: Data(data.prefix(headerLength)))
        let export: PortableExport
        do {
            let earlier = try (crypto as? any EarlierPortableExportReading)?.earlierExport(from: plaintext)
            export = try earlier ?? JSONDecoder().decode(PortableExport.self, from: plaintext)
        } catch { throw PortableExportError.wrongPasswordOrDamaged }
        guard export.version == 1 else { throw PortableExportError.unsupportedVersion }
        return export.forTransfer
    }
}
