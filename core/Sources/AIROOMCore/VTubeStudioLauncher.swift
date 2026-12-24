import Foundation

/// Orders the host-provided launches and waits for each port.
///
/// Every instance of the app takes the first free API port from 8001 up and
/// names its NDI output by start order too ("Live2D Camera NDI5", then
/// "… NDI5 2"). Starting one, waiting for its port, then starting the next
/// keeps ports and OBS sources the same every time.
public struct VTubeStudioLauncher: Sendable {
    public enum Failure: Error, LocalizedError, Equatable {
        case notInstalled
        case launchFailed(String)
        case portNeverOpened(Int)

        public var errorDescription: String? {
            switch self {
            case .notInstalled:
                return "找不到原生版 VTube Studio（/Applications/VTubeStudio.app）。"
            case .launchFailed(let reason):
                return "無法開啟 VTube Studio：\(reason)"
            case .portNeverOpened(let port):
                return "VTube Studio 已開啟，但連接埠 \(port) 一直沒有回應。請在 VTS 設定開啟「Start API」（兩個實例共用設定，開一次即可），再按一次「開啟 VTube Studio」。"
            }
        }
    }

    public var locate: @Sendable () -> URL?
    public var isListening: @Sendable (Int) async -> Bool
    public var launch: @Sendable (URL) throws -> Void
    public var sleep: @Sendable (TimeInterval) async -> Void

    public init(locate: @escaping @Sendable () -> URL? = { nil },
                isListening: @escaping @Sendable (Int) async -> Bool,
                launch: @escaping @Sendable (URL) throws -> Void,
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.locate = locate
        self.isListening = isListening
        self.launch = launch
        self.sleep = sleep
    }

    /// Opens one instance per port that is not answering yet, lowest port
    /// first, waiting for each before the next. Returns the ports it started.
    @discardableResult
    public func start(ports: [Int], app: URL, timeout: TimeInterval = 60,
                      progress: @escaping @Sendable (Int) async -> Void = { _ in }) async throws -> [Int] {
        var started: [Int] = []
        for port in Array(Set(ports)).sorted() {
            if await isListening(port) { continue }
            await progress(port)
            try launch(app)
            var waited: TimeInterval = 0
            while !(await isListening(port)) {
                guard waited < timeout else { throw Failure.portNeverOpened(port) }
                await sleep(0.5); waited += 0.5
            }
            started.append(port)
        }
        return started
    }
}
