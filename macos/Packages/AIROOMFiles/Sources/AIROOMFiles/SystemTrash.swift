import Foundation

/// Default for the Mac host. Other hosts must supply a reversible move.
/// Never fall back to deleting the item when a trash provider is unavailable.
public struct SystemTrash {
    private let manager: FileManager

    public init(manager: FileManager = .default) { self.manager = manager }

    @discardableResult
    public func move(_ item: URL) throws -> URL {
        _ = try filePath(item)
        #if os(macOS)
        var destination: NSURL?
        try manager.trashItem(at: item, resultingItemURL: &destination)
        return destination.map { $0 as URL } ?? manager.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }
}
