#if os(Windows)
import Foundation

/// Compare names before OBS creates or repurposes a global source. Only the
/// comparison key is folded. The source still uses the original spelling.
enum OBSSceneNames {
    static func key(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping
            .folding(options: .caseInsensitive, locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func check(_ names: [String]) throws {
        var seen: Set<String> = []
        for name in names {
            let folded = key(name)
            // Format scalars include the joiners in emoji. Reject control codes,
            // including an embedded NUL, without rejecting those display names.
            guard !folded.isEmpty, !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
                  seen.insert(folded).inserted else { throw OBSError.invalidHostNames }
        }
    }
}
#endif
