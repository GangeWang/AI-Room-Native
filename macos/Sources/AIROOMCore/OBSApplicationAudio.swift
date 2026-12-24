import Foundation

/// AI Room's own sound in OBS.
///
/// OBS caches running applications when the source loads. Asking for its
/// numeric capture modes rebuilds source properties without exporting the
/// list of running apps. An empty overlay then restarts the existing capture.
/// Also done while the owner is already recording or streaming: the source only
/// carries AI Room's own sound.
@MainActor
struct OBSApplicationAudio {
    enum Outcome {
        /// Nothing to refresh, or the opening it was for no longer stands.
        case untouched
        case refreshed
        case failed(any Error)
    }

    let client: any OBSControlClient
    let applicationID: String?

    func refresh(while current: () -> Bool) async -> Outcome {
        let name = OBSProtocol.audioInput
        let input: [String: JSONValue] = ["inputName": .string(name)]
        guard current(), let app = applicationID, !app.isEmpty else { return .untouched }
        do {
            let config = try await client.request("GetInputSettings", input)
            guard current(),
                  config["inputKind"]?.string == OBSProtocol.audioKind,
                  config["inputSettings"]?["type"]?.number == 1,
                  config["inputSettings"]?["application"]?.string == app else { return .untouched }
            let modes = try await client.request("GetInputPropertiesListPropertyItems",
                ["inputName": .string(name), "propertyName": .string("type")])
            guard current() else { return .untouched }
            guard modes["propertyItems"]?.array?.contains(where: { $0["itemValue"]?.number == 1 }) == true else {
                throw OBSError.unexpected(name)
            }
            try await client.request("SetInputSettings",
                ["inputName": .string(name), "inputSettings": .object([:]), "overlay": .bool(true)])
            return current() ? .refreshed : .untouched
        } catch OBSError.inputNotFound {
            // The scene need not include an application audio source.
            return .untouched
        } catch {
            return current() ? .failed(error) : .untouched
        }
    }
}
