import AIROOMCore
import Foundation

extension LiveStageIssue {
    var displayText: String {
        switch self {
        case .client(let error): error.localizedDescription
        case .launcher(let error): error.localizedDescription
        case let .armParameter(name, reason): "建立手臂參數 \(name) 失敗：\(reason)"
        case .modelUnavailable: "這個 VTube Studio 裡找不到指定的模型，先沿用目前開著的模型。"
        case .modelBusy(let code):
            VTSError.api(code: code, message: "VTube Studio 目前不能換模型，通常是 VTS 視窗裡有對話框或設定視窗開著（例如 Auto-Setup 詢問）。關掉後再按「連線」。").localizedDescription
        case .reconnectTimedOut: "VTube Studio 斷線，自動重連約 5 分鐘仍連不上。開好 VTS 後請按「連線」。"
        case .other(let detail): detail
        }
    }
}

extension LiveStageLaunch {
    var displayText: String {
        switch self {
        case .checking: "檢查 VTube Studio…"
        case .opening(let port): "正在開啟 VTube Studio（連接埠 \(port)）…"
        }
    }
}

extension LiveRigSample {
    var displayText: String {
        let detail: String
        switch trace {
        case nil:
            detail = "待機"
        case let .pose(segment, angle):
            detail = "第 \(segment) 段 → head \(angle.map { String(Int($0)) } ?? "-")"
        case let .playback(segment, rig, client, connected):
            detail = "第 \(segment) 段 · rig=\(rig) client=\(client) 連線=\(connected)"
        }
        return String(format: "骨架串流：已送出 %d 幀 · FaceAngleX %.1f · 嘴 %.2f · %@", frames, headX, mouth, detail)
            + (error.map { " · \($0)" } ?? "")
    }
}
