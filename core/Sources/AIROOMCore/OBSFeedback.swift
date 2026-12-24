import Foundation

/// Preserve protocol errors for hosts that handle them separately. File and
/// background providers may also return errors without an OBS code.
public enum OBSFailure: Equatable, Sendable {
    case client(OBSError)
    case other(String)

    init(_ error: any Error) {
        if let error = error as? OBSError { self = .client(error) }
        else { self = .other(error.localizedDescription) }
    }
}

public enum OBSSceneStatus: Equatable, Sendable {
    public struct MissingSource: Equatable, Sendable {
        public let host: String
        public let stream: String
    }

    case notConnected
    case building
    case ready(scene: String)
    case missingSources([MissingSource])
    case failed(OBSFailure)
}

/// An unordered set expresses which outputs are affected. Their display order
/// belongs to the front end, independent of the order of the WebSocket events.
public enum OBSOutputStatus: Equatable, Sendable {
    case awaitingStart
    case active(Set<OBSOutputEvent.Output>)
    case stopping
    case awaitingStop
    case disconnected
    case stopped(Set<OBSOutputEvent.Output>)
    case confirmed
}

public enum OBSWarning: Equatable, Sendable {
    case notConnected
    /// The show started speaking before OBS finished its opening requests.
    case openingDelayed
    case missingScene(String)
    /// We could not confirm the live program before starting a new output.
    case sceneUnconfirmed(String)
    case statusUnavailable(OBSOutputEvent.Output, OBSFailure)
    case startPending(OBSOutputEvent.Output)
    case startRejected(OBSOutputEvent.Output, reason: String)
    case verifyStopped(Set<OBSOutputEvent.Output>)
    case inputUpdateFailed(name: String, cause: OBSFailure)
}
