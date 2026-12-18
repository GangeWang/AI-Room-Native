import Foundation
import AIROOMCrypto

// Preserve the Core API for clients that supply a hash service or consume a stream.
public typealias SHA256Hashing = AIROOMCrypto.SHA256Hashing
public typealias SHA256Stream = AIROOMCrypto.SHA256Stream

/// Reading a file the owner picked, with whatever permission the platform asks for.
public protocol ScopedFileAccess: Sendable {
    func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T
}

/// Speaking a live show's lines aloud. Returns once playback finishes or `stop()` is called;
/// `onMouth` receives 0...1 mouth openness while speaking and a final 0.
@MainActor
public protocol SpeechPlaying: AnyObject {
    func stop()
    func speak(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage,
               onMouth: @escaping (Double) async -> Void) async
}

/// Supplies 1-based page numbers, selectable text and rendered JPEGs in order.
package protocol PDFPageRendering: Sendable {
    func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
                receive: (Int, String, Data) throws -> Void) throws
}

/// The implementations used when a caller does not pass its own.
enum PlatformDefaults {
    static let sha256: any SHA256Hashing = PlatformSHA256()

    #if canImport(Darwin)
    static let fileAccess: any ScopedFileAccess = SecurityScopedFileAccess()
    #endif

    #if canImport(AVFoundation)
    @MainActor static func makeSpeech() -> any SpeechPlaying { SpeechPlayer() }
    #endif
}

#if !canImport(Darwin)
#error("AIROOMCore needs a ScopedFileAccess for this platform: add it and set PlatformDefaults.fileAccess.")
#endif
#if !canImport(AVFoundation)
#error("AIROOMCore needs a SpeechPlaying for this platform: add it and PlatformDefaults.makeSpeech().")
#endif

/// SHA-256 through the platform's `SHA256Hashing`.
public enum ContentHash {
    public static func sha256(_ data: Data) -> Data { PlatformDefaults.sha256.hash(data) }
    public static func sha256Hex(_ data: Data) -> String { hex(sha256(data)) }
    public static func sha256Stream() -> any SHA256Stream { PlatformDefaults.sha256.makeStream() }
    public static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
