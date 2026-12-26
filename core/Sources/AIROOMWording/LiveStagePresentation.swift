import AIROOMCore
import Foundation

extension LiveStageIssue {
    package func displayText(language: InterfaceLanguage) -> String {
        #if os(Windows)
        if case .launcher(.notInstalled) = self {
            return language == .english
                ? "VTube Studio was not found in Steam. Install and run it once, or open it yourself and connect."
                : "在 Steam 找不到 VTube Studio。請先安裝並開啟一次，或手動開啟後連線。"
        }
        #endif
        if language == .english {
            switch self {
            case .client(let error):
                switch error {
                case let .api(code, message): return "VTube Studio error \(code): \(message)"
                case .notAuthenticated(let reason):
                    return "VTube Studio did not authorize the plugin: \(reason == VTSError.declined ? "it was declined, or the token is not valid" : reason)"
                case .timedOut(let type): return "VTube Studio did not respond (\(type)). Open VTS and enable Start API in Settings."
                case .disconnected: return "Not connected to VTube Studio."
                case .unexpectedResponse(let type): return "Unexpected VTube Studio response: \(type)"
                case .unknownHotkey(let id): return "The current model has no hotkey named \(id)."
                case .needsApproval: return "VTube Studio authorization expired. Click Connect, then Allow in VTS."
                }
            case .launcher(let error):
                switch error {
                case .notInstalled: return "Native VTube Studio not found at /Applications/VTubeStudio.app."
                case .launchFailed(let reason): return "Could not open VTube Studio: \(reason)"
                case .portNeverOpened(let port):
                    return "VTube Studio opened, but port \(port) did not respond. Enable Start API in VTS for both instances and click Open VTube Studio again."
                }
            case let .armParameter(name, cause): return "Could not create arm parameter \(name): \(cause.displayText(language: language))"
            case .modelUnavailable: return "The selected model is missing in this VTube Studio instance. Keeping the current model."
            case .modelBusy(let code):
                return "VTube Studio error \(code): Cannot switch models. Close any dialogs or settings windows in VTS, then click Connect."
            case .reconnectTimedOut: return "Could not reconnect to VTube Studio after about 5 minutes. Open VTS, then click Connect."
            case .other(let detail): return LivePresentation(language: language).failure(detail)
            }
        }
        return renderChinese()
    }

    private func renderChinese() -> String {
        switch self {
        case .client(let error): error.localizedDescription
        case .launcher(let error): error.localizedDescription
        case let .armParameter(name, cause): "建立手臂參數 \(name) 失敗：\(cause.displayText(language: .zhTW))"
        case .modelUnavailable: "這個 VTube Studio 裡找不到指定的模型，先沿用目前開著的模型。"
        case .modelBusy(let code):
            VTSError.api(code: code, message: "VTube Studio 目前不能換模型，通常是 VTS 視窗裡有對話框或設定視窗開著（例如 Auto-Setup 詢問）。關掉後再按「連線」。").localizedDescription
        case .reconnectTimedOut: "VTube Studio 斷線，自動重連約 5 分鐘仍連不上。開好 VTS 後請按「連線」。"
        case .other(let detail): LivePresentation(language: .zhTW).failure(detail)
        }
    }
}

extension LiveStageLaunch {
    package func displayText(language: InterfaceLanguage) -> String {
        switch self {
        case .checking: language == .english ? "Checking VTube Studio…" : "檢查 VTube Studio…"
        case .opening(let port): language == .english ? "Opening VTube Studio on port \(port)…" : "正在開啟 VTube Studio（連接埠 \(port)）…"
        }
    }
}

private extension VTSStreamDiagnostic {
    func displayText(language: InterfaceLanguage) -> String {
        switch self {
        case .sendFailed(let detail):
            language == .english ? "Failed to send parameters: \(detail)" : "送出參數失敗：\(detail)"
        case let .api(code, message):
            language == .english ? "VTube Studio error \(code): \(message)" : "VTube Studio 錯誤 \(code)：\(message)"
        }
    }
}

extension LiveRigSample {
    package func displayText(language: InterfaceLanguage) -> String {
        let english = language == .english
        let detail: String
        switch trace {
        case nil:
            detail = english ? "Idle" : "待機"
        case let .pose(segment, angle):
            let head = angle.map { String(Int($0)) } ?? "-"
            detail = english ? "Segment \(segment) → head \(head)" : "第 \(segment) 段 → head \(head)"
        case let .playback(segment, rig, client, connected):
            detail = english ? "Segment \(segment) · rig=\(rig) client=\(client) connected=\(connected)"
                             : "第 \(segment) 段 · rig=\(rig) client=\(client) 連線=\(connected)"
        }
        let format = english ? "Rig stream: %d frames sent · FaceAngleX %.1f · Mouth %.2f · %@"
                             : "骨架串流：已送出 %d 幀 · FaceAngleX %.1f · 嘴 %.2f · %@"
        return String(format: format, frames, headX, mouth, detail)
            + (error.map { " · \($0.displayText(language: language))" } ?? "")
    }
}
