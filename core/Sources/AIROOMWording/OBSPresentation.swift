import AIROOMCore
import Foundation

private extension InterfaceLanguage {
    /// OBS's own comment stays as it is; AI Room's reason for not sending the request follows the interface.
    func obsReason(_ saved: String) -> String {
        guard self == .english, let reason = OBSLocalReason(rawValue: saved) else { return saved }
        return switch reason {
        case .outputChanged: "The OBS output has changed."
        case .outputActive: "The OBS output is already active."
        }
    }
}

extension OBSFailure {
    package func displayText(language: InterfaceLanguage) -> String {
        switch self {
        case .client(let error):
            guard language == .english else { return error.localizedDescription }
            switch error {
            case .unexpected(let what): return "Unexpected OBS response: \(what)"
            case .inputNotFound(let comment): return "OBS rejected GetInputSettings: \(comment)"
            case .sceneNotFound(let comment): return "OBS rejected SetCurrentProgramScene: \(comment)"
            case .authenticationFailed: return "Check the OBS WebSocket password and make sure the server is enabled."
            case let .requestFailed(type, comment): return "OBS rejected \(type): \(language.obsReason(comment))"
            case .disconnected: return "Disconnected from OBS."
            case .timedOut(let type): return "OBS did not respond to \(type)."
            #if os(Windows)
            case .localNDIHostUnavailable: return "Could not identify this computer. No NDI sources were set."
            case .invalidHostNames:
                return "Give each avatar a distinct display name. Avoid blank names, control characters and differences in case, spacing or character width alone."
            case .invalidNDIPorts:
                return "Assign a different VTube Studio port from 8001 to 65535 to each avatar."
            case .unexpectedNDIInput(let name):
                return "“\(OBSProtocol.sceneName)” includes an unselected NDI source, “\(name)”. Hide it in OBS or adjust the hosts before rebuilding."
            case .incompleteSceneList:
                return "Could not verify all OBS scenes and sources. Check the connection or multi-canvas settings."
            case .ambiguousSceneInput(let name):
                return "Could not verify that “\(name)” belongs only to “\(OBSProtocol.sceneName)”. Check for duplicate or shared sources in OBS."
            case .missingTextInput(let name):
                return "OBS has no source named “\(name)”. Skipped this update. Build the AI Room scene to use this panel."
            #endif
            }
        case .other(let description): return OBSPresentation(language: language).failure(description)
        }
    }
}

package struct OBSPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    private func title(_ output: OBSOutputEvent.Output) -> String {
        switch output {
        case .record: pick("錄影", "recording")
        case .stream: pick("推流", "streaming")
        }
    }

    private func names(_ outputs: Set<OBSOutputEvent.Output>) -> String {
        outputs.map(title).sorted().joined(separator: pick("、", " and "))
    }

    package func scene(_ state: OBSSceneStatus) -> String {
        switch state {
        case .notConnected: return pick("請先連上 OBS。", "Connect to OBS first.")
        case .building: return pick("正在建立場景……", "Building the scene…")
        case .ready(let scene): return pick("場景「\(scene)」已就緒。", "Scene “\(scene)” is ready.")
        case .missingSources(let sources):
            if language == .english {
                let missing = sources.map { "\($0.host) (\($0.stream))" }.joined(separator: ", ")
                return "Scene created. OBS will connect these NDI sources when available: \(missing). If the screen stays black, check NDI output in VTube Studio."
            }
            let missing = sources.map { "\($0.host)（\($0.stream)）" }.joined(separator: "、")
            return "場景已建立。OBS 還沒看到這些 NDI 畫面，已先填好名稱，出現後會自動接上：\(missing)。若一直是黑的，請確認那個 VTube Studio 有開 NDI 輸出。"
        case .failed(let cause): return pick("建立場景失敗：\(cause.displayText(language: language))", "Could not build the scene: \(cause.displayText(language: language))")
        }
    }

    package func output(_ state: OBSOutputStatus) -> String {
        switch state {
        case .awaitingStart: pick("OBS 輸出啟動待確認", "Waiting for OBS to confirm the start")
        case .active(let outputs):
            pick(outputs.map { title($0) + "中" }.sorted().joined(separator: "、"), "Active: \(names(outputs))")
        case .stopping: pick("OBS 收播處理中……", "Stopping OBS outputs…")
        case .awaitingStop: pick("OBS 停止待確認", "Waiting for OBS to confirm the stop")
        case .disconnected: pick("OBS 連線中斷，輸出狀態待確認", "Disconnected from OBS. Check the output status.")
        case .stopped(let outputs): pick("收播時已停止\(names(outputs))。", "Stopped at the end of the show: \(names(outputs)).")
        case .confirmed: pick("已確認 OBS 輸出狀態。", "OBS output status confirmed.")
        }
    }

    package func warning(_ value: OBSWarning) -> String {
        switch value {
        case .notConnected: pick("OBS 沒連上，這場直播不會更新 OBS。", "OBS is disconnected. This show will not update OBS.")
        case .openingDelayed: pick("OBS 沒有及時準備好，直播已先開始。錄影或推流可能漏掉開頭，也可能沒有聲音。", "The show started before OBS was ready. The recording or stream may miss the beginning or have no audio.")
        case .missingScene(let name): pick("OBS 裡找不到場景「\(name)」。已略過新錄影或推流。請先按「建立／更新直播場景」。", "OBS could not find the scene “\(name)”. No new recording or stream was started. Click “Build or repair the scene” first.")
        case .sceneUnconfirmed(let name): pick("無法確認 OBS 正在播出「\(name)」。已略過尚未開始的錄影或推流，請檢查節目場景。", "Could not confirm that “\(name)” is on air. No new recording or stream was started. Check the OBS program scene.")
        case let .statusUnavailable(output, cause): pick("無法確認 OBS 的\(title(output))狀態：\(cause.displayText(language: language))", "Could not check OBS \(title(output)) status: \(cause.displayText(language: language))")
        case .startPending(let output): pick("OBS 啟動\(title(output))的結果待確認。", "Waiting for OBS to confirm that \(title(output)) started.")
        case let .startRejected(output, reason): pick("OBS 沒有開始\(title(output))：\(reason)", "OBS did not start \(title(output)): \(language.obsReason(reason))")
        case .verifyStopped(let outputs):
            pick("請到 OBS 確認\(names(outputs))是否已停止。", "Check in OBS that \(names(outputs)) stopped.")
        case let .inputUpdateFailed(name, cause) where name == OBSProtocol.audioInput:
            pick("OBS 無法確認 AI Room 收音，錄影或直播可能沒有聲音。請檢查音訊來源。\(cause.displayText(language: language))", "OBS could not verify AI Room audio. The recording or stream may have no sound. Check the audio source. \(cause.displayText(language: language))")
        case let .inputUpdateFailed(name, cause): pick("OBS 更新「\(name)」失敗：\(cause.displayText(language: language))", "OBS could not update “\(name)”: \(cause.displayText(language: language))")
        }
    }
}

/// Render from the single published snapshot. Reading the director again here
/// could mix two different connection or output updates.
extension OBSShowDirector.Snapshot {
    package func sceneStatus(language: InterfaceLanguage) -> String? { scene.map(OBSPresentation(language: language).scene) }
    package func outputStatus(language: InterfaceLanguage) -> String? { output.map(OBSPresentation(language: language).output) }
    package func lastWarning(language: InterfaceLanguage) -> String? { warning.map(OBSPresentation(language: language).warning) }
}
