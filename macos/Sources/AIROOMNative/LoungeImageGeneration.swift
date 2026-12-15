import Foundation
import AIROOMCore

/// Lounge pictures: reads a picked reference file (with the sandbox's permission) and
/// hands the rest to the core's image generation.
@MainActor
final class LoungeImageGeneration {
    private let engine: ImageGenerationEngine

    init(engine: ImageGenerationEngine) { self.engine = engine }

    /// Stores a picked picture as a reference for an image request (PNG, JPG or WebP, up to 5 MB).
    func storeImageReference(_ url: URL) -> RoomImage? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return engine.storeReference(try? Data(contentsOf: url), fileName: url.lastPathComponent)
    }

    func imageData(_ image: RoomImage) -> Data? { engine.imageData(image) }
}
