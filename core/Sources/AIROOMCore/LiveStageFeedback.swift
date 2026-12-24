import Foundation

public enum LiveStageIssue: Error, Equatable, Sendable {
    case client(VTSError)
    case launcher(VTubeStudioLauncher.Failure)
    indirect case armParameter(name: String, cause: LiveStageIssue)
    case modelUnavailable
    case modelBusy(code: Int)
    case reconnectTimedOut
    case other(String)

    /// A busy model is specific to the last failed model-load attempt. Other
    /// operations may return the same API code and must keep their own details.
    static func failedModelChange(code: Int, message: String) -> Self {
        code == 154 ? .modelBusy(code: code) : .client(.api(code: code, message: message))
    }

    init(_ error: any Error) {
        switch error {
        case let issue as LiveStageIssue: self = issue
        case let cause as VTSError: self = .client(cause)
        case let cause as VTubeStudioLauncher.Failure: self = .launcher(cause)
        default: self = .other(error.localizedDescription)
        }
    }
}

public enum LiveStageLaunch: Equatable, Sendable {
    case checking
    case opening(port: Int)
}

/// Capture a single sample before the next frame or another speaker changes the trace.
public struct LiveRigSample: Equatable, Sendable {
    public enum Trace: Equatable, Sendable {
        case pose(segment: Int, headX: Double?)
        case playback(segment: Int, rig: Bool, client: Bool, connected: Bool)
    }

    public let frames: Int
    public let headX: Double
    public let mouth: Double
    public let trace: Trace?
    public let error: VTSStreamDiagnostic?
}
