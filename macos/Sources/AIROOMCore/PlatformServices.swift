import Foundation

// Platform-specific services the core uses. Each platform supplies its own implementation:
// security and cryptography have a best answer per platform, so none is shared here.
// Apple platforms: ApplePlatformServices.swift, and SpeechPlayer for speech.
// Another platform must add its implementations and its line in `PlatformDefaults` before the
// core builds there; until then the `#error` lines below stop the build instead of falling
// back to something that only looks like it works.

/// SHA-256, for fingerprints, file digests and keys.
public protocol SHA256Hashing: Sendable {
    func hash(_ data: Data) -> Data
    /// For data read in pieces, such as a large file.
    func makeStream() -> any SHA256Stream
}

public protocol SHA256Stream: AnyObject {
    func update(_ data: Data)
    func finalize() -> Data
}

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
protocol PDFPageRendering: Sendable {
    func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
                receive: (Int, String, Data) throws -> Void) throws
}

/// The implementations used when a caller does not pass its own.
enum PlatformDefaults {
    #if canImport(PDFKit) && canImport(ImageIO)
    static let pdfRenderer: any PDFPageRendering = ApplePDFRenderer()
    #else
    #error("Provide a PDFPageRendering adapter for this platform.")
    #endif

    #if canImport(CryptoKit)
    static let sha256: any SHA256Hashing = CryptoKitSHA256()
    #endif

    #if canImport(Darwin)
    static let fileAccess: any ScopedFileAccess = SecurityScopedFileAccess()
    #endif

    #if canImport(AVFoundation)
    @MainActor static func makeSpeech() -> any SpeechPlaying { SpeechPlayer() }
    #endif
}

#if !canImport(CryptoKit)
#error("AIROOMCore needs a SHA256Hashing for this platform: add it and set PlatformDefaults.sha256.")
#endif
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
