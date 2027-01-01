import Foundation
import AIROOMCore

/// Reads lounge pictures from the store or holds a new selection for the sheet.
@MainActor
final class LoungeImageGeneration {
    private let engine: ImageGenerationEngine

    init(engine: ImageGenerationEngine) { self.engine = engine }

    func pickImageReference(_ url: URL) -> LoungeImageReference? { engine.pickReference(url) }

    func imageData(_ image: RoomImage) -> Data? { engine.imagePreview(image).data }

    func preview(_ image: RoomImage) async -> Data? {
        await AttachmentPreviewReader.read { engine.imagePreview(image) }
    }
}
