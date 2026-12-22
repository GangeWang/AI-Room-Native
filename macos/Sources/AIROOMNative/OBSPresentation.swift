import AIROOMCore
import Foundation

extension OBSFailure {
    var displayText: String {
        switch self {
        case .client(let error): error.localizedDescription
        case .other(let description): description
        }
    }
}

private extension OBSOutputEvent.Output {
    var title: String {
        switch self {
        case .record: "錄影"
        case .stream: "推流"
        }
    }
}

enum OBSPresentation {
    static func scene(_ state: OBSSceneStatus) -> String {
        switch state {
        case .notConnected: return "請先連上 OBS。"
        case .building: return "正在建立場景……"
        case .ready(let scene): return "場景「\(scene)」已就緒。"
        case .missingSources(let sources):
            let missing = sources.map { "\($0.host)（\($0.stream)）" }.joined(separator: "、")
            return "場景已建立。OBS 還沒看到這些 NDI 畫面，已先填好名稱，出現後會自動接上：\(missing)。若一直是黑的，請確認那個 VTube Studio 有開 NDI 輸出。"
        case .failed(let cause): return "建立場景失敗：\(cause.displayText)"
        }
    }

    static func output(_ state: OBSOutputStatus) -> String {
        switch state {
        case .awaitingStart: "OBS 輸出啟動待確認"
        case .active(let outputs): outputs.map { $0.title + "中" }.sorted().joined(separator: "、")
        case .stopping: "OBS 收播處理中……"
        case .awaitingStop: "OBS 停止待確認"
        case .disconnected: "OBS 連線中斷，輸出狀態待確認"
        case .stopped(let outputs): "收播時已停止" + outputs.map(\.title).sorted().joined(separator: "、") + "。"
        case .confirmed: "已確認 OBS 輸出狀態。"
        }
    }

    static func warning(_ value: OBSWarning) -> String {
        switch value {
        case .notConnected: "OBS 沒連上，這場直播不會更新 OBS。"
        case .openingDelayed: "OBS 沒有及時準備好，直播已先開始。錄影或推流可能漏掉開頭，也可能沒有聲音。"
        case .missingScene(let name): "OBS 裡找不到場景「\(name)」。已略過新錄影或推流。請先按「建立／更新直播場景」。"
        case .sceneUnconfirmed(let name): "無法確認 OBS 正在播出「\(name)」。已略過尚未開始的錄影或推流，請檢查節目場景。"
        case let .statusUnavailable(output, cause): "無法確認 OBS 的\(output.title)狀態：\(cause.displayText)"
        case .startPending(let output): "OBS 啟動\(output.title)的結果待確認。"
        case let .startRejected(output, reason): "OBS 沒有開始\(output.title)：\(reason)"
        case .verifyStopped(let outputs):
            "請到 OBS 確認" + outputs.map(\.title).sorted().joined(separator: "、") + "是否已停止。"
        case let .inputUpdateFailed(name, cause) where name == OBSProtocol.audioInput:
            "OBS 無法確認 AI Room 收音，錄影或直播可能沒有聲音。請檢查音訊來源。\(cause.displayText)"
        case let .inputUpdateFailed(name, cause): "OBS 更新「\(name)」失敗：\(cause.displayText)"
        }
    }
}

/// Render from the single published snapshot. Reading the director again here
/// could mix two different connection or output updates.
extension OBSShowDirector.Snapshot {
    var sceneStatus: String? { scene.map(OBSPresentation.scene) }
    var outputStatus: String? { output.map(OBSPresentation.output) }
    var lastWarning: String? { warning.map(OBSPresentation.warning) }
}
