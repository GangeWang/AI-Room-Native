import AIROOMWording
import Foundation
import XCTest
import AIROOMCore
import AIROOMAppleStage
@testable import AIROOMNative

final class LiveOBSRecordingCheck: XCTestCase {
    @MainActor
    func testRealOBSRecordsAndStopsThroughAIROOM() async throws {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        guard let destination = env["AIROOM_OBS_QA_ARTIFACT"],
              let allowed = env["AIROOM_OBS_QA_RECORDINGS"] else {
            throw XCTSkip("This check requires the existing isolated OBS QA profile.")
        }

        let port = try XCTUnwrap(env["AIROOM_OBS_QA_PORT"].flatMap(Int.init))
        let password = try XCTUnwrap(env["AIROOM_OBS_QA_PASSWORD"])
        let observer = OBSClient()
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "Desk QA471")), waitsForRelease: true),
            .codex: .init(result: .success(CLIRunResult(text: "Unused desk reply")), waitsForRelease: true),
        ])
        let stateRoot = fm.temporaryDirectory.appendingPathComponent("airoom-desk-obs-\(UUID())", isDirectory: true)
        defer { try? fm.removeItem(at: stateRoot) }
        defer { runner.requests.forEach { runner.release($0.id) } }
        let state = try LocalStateStore(root: stateRoot, protector: TestStateProtector())
        try state.save(SavedState(
            rooms: [TeamRoom(title: "OBS fixture", participants: [.claude], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "AI Room #471 QA", maxTurns: 2),
            liveStage: LiveStageSettings(agentBodies: false,
                obs: OBSSettings(enabled: true, port: port, password: password, output: .record))))
        let model = WorkbenchModel(store: state, startsBackgroundWork: false, runner: runner)
        try await waitFor("Workbench did not load the isolated fixture") { model.lifecycle.host.isLoaded && model.archiveStore.storage == .saved }
        let store = model.live
        let obs = store.obs
        let version = try await observer.connect(port: port, password: password)
        let previousRecord = try await observer.request("GetRecordStatus")
        let previousStream = try await observer.request("GetStreamStatus")
        guard previousRecord["outputActive"]?.bool == false, previousStream["outputActive"]?.bool == false else {
            throw CheckError("An existing OBS output is active.")
        }
        let profiles = try await observer.request("GetProfileList")
        let collections = try await observer.request("GetSceneCollectionList")
        let originalProfile = try XCTUnwrap(profiles["currentProfileName"]?.string)
        let originalCollection = try XCTUnwrap(collections["currentSceneCollectionName"]?.string)
        guard originalProfile == "Untitled" && originalCollection == "Untitled" else {
            throw CheckError("Original selection does not match preflight")
        }
        print("OBS_QA baselineVerified=true")
        let qaProfile = "AI Room QA 65", qaCollection = "AI Room QA Voice 65"
        guard profiles["profiles"]?.array?.contains(.string(qaProfile)) == true,
              collections["sceneCollections"]?.array?.contains(.string(qaCollection)) == true else {
            throw CheckError("The existing QA profile or scene collection is missing.")
        }

        var qaProgramScene: String?
        var textSettings: [String: JSONValue] = [:]
        var ownedRecording = false
        let toneFile = try XCTUnwrap(env["AIROOM_OBS_TEST_WAV"])
        let tone = "AI Room QA471 calibration \(UUID())"
        var createdTone = false

        func cleanup() async throws {
            let recording = try await observer.request("GetRecordStatus")["outputActive"]?.bool
            if recording == true, ownedRecording {
                try await observer.request("StopRecord", timeout: 30)
            }
            let recordingNow = try await observer.request("GetRecordStatus")["outputActive"]?.bool
            let streamingNow = try await observer.request("GetStreamStatus")["outputActive"]?.bool
            guard recordingNow == false, streamingNow == false else {
                throw CheckError("An OBS output is still active. Profile cleanup was deferred.")
            }
            if createdTone {
                let owner = try await observer.request("GetInputSettings", ["inputName": .string(tone)])
                guard owner["inputSettings"]?["local_file"]?.string == toneFile else {
                    throw CheckError("Unexpected input while cleaning up")
                }
                try await observer.request("RemoveInput", ["inputName": .string(tone)])
                createdTone = false
                print("OBS_QA calibrationSourceRemoved=true")
            }
            for (name, text) in textSettings {
                try await observer.request("SetInputSettings", ["inputName": .string(name), "inputSettings": .object(["text": text])])
            }
            if let qaProgramScene {
                try await observer.request("SetCurrentProgramScene", ["sceneName": .string(qaProgramScene)])
            }
            if originalCollection != qaCollection {
                try await observer.request("SetCurrentSceneCollection", ["sceneCollectionName": .string(originalCollection)], timeout: 45)
            }
            if originalProfile != qaProfile {
                try await observer.request("SetCurrentProfile", ["profileName": .string(originalProfile)])
            }
            let restoredCollection = try await observer.request("GetSceneCollectionList")["currentSceneCollectionName"]?.string
            let restoredProfile = try await observer.request("GetProfileList")["currentProfileName"]?.string
            guard restoredCollection == originalCollection, restoredProfile == originalProfile else {
                throw CheckError("The original OBS selection was not restored.")
            }
            await obs.disconnect()
            await observer.disconnect()
        }

        do {
            if originalProfile != qaProfile {
                try await observer.request("SetCurrentProfile", ["profileName": .string(qaProfile)])
            }
            if originalCollection != qaCollection {
                try await observer.request("SetCurrentSceneCollection", ["sceneCollectionName": .string(qaCollection)], timeout: 45)
            }
            let selectedScene = try await observer.request("GetCurrentProgramScene")
            qaProgramScene = try XCTUnwrap(selectedScene["currentProgramSceneName"]?.string)
            for name in [OBSProtocol.topicInput, OBSProtocol.chatInput] {
                if let current = try? await observer.request("GetInputSettings", ["inputName": .string(name)]),
                   let text = current["inputSettings"]?["text"]?.string {
                    textSettings[name] = .string(text)
                }
            }

            let target = try await observer.request("GetRecordDirectory")
            let directory = URL(fileURLWithPath: try XCTUnwrap(target["recordDirectory"]?.string)).resolvingSymlinksInPath()
            let allowedPath = URL(fileURLWithPath: allowed).resolvingSymlinksInPath().path
            guard directory.path == allowedPath || directory.path.hasPrefix(allowedPath + "/") else {
                throw CheckError("The QA profile is not writing to the approved recording directory.")
            }
            guard qaProgramScene == OBSProtocol.sceneName else { throw CheckError("QA scene must be the saved scene") }
            let settings = try await observer.request("GetInputSettings", ["inputName": .string("AI Room 背景圖")])
            let file = try XCTUnwrap(settings["inputSettings"]?["file"]?.string)
            guard URL(fileURLWithPath:file).lastPathComponent == "live-background-1920x1080.png" else { throw CheckError("Unexpected image") }
            try await observer.request("SetCurrentProgramScene", ["sceneName": .string("Scene")])
            let held = try await observer.request("GetCurrentProgramScene")
            guard held["currentProgramSceneName"]?.string == "Scene" else { throw CheckError("No staging scene") }
            print("OBS_QA initial=Scene")
            let before = Set(try fm.contentsOfDirectory(atPath: directory.path))
            store.startLiveShow()
            XCTAssertTrue(store.liveActive)
            try await waitFor("LiveStore did not start its fixture co-host") { !runner.requests.isEmpty }
            try await waitFor("AI Room did not confirm recording") { obs.snapshot.outputStatus(language: .zhTW) == "錄影中" }
            ownedRecording = true
            guard try await observer.request("GetStreamStatus")["outputActive"]?.bool == false else {
                throw CheckError("Cannot calibrate during streaming")
            }
            let created = try await observer.request("CreateInput", [
                "sceneName": .string(OBSProtocol.sceneName), "inputName": .string(tone),
                "inputKind": .string("ffmpeg_source"), "sceneItemEnabled": .bool(false),
                "inputSettings": .object(["is_local_file": .bool(true), "local_file": .string(toneFile),
                                          "restart_on_activate": .bool(true), "close_when_inactive": .bool(true)])])
            createdTone = true
            let number = try XCTUnwrap(created["sceneItemId"]?.number)
            let monitor = try await observer.request("GetInputAudioMonitorType", ["inputName": .string(tone)])
            guard monitor["monitorType"]?.string == "OBS_MONITORING_TYPE_NONE" else {
                throw CheckError("Monitoring is enabled. Calibration source stays disabled.")
            }
            try await observer.request("SetSceneItemEnabled", [
                "sceneName": .string(OBSProtocol.sceneName), "sceneItemId": .number(number), "sceneItemEnabled": .bool(true)])
            print("OBS_QA monitoring=off calibration=997Hz lengthMs=800")
            let active = try await observer.request("GetCurrentProgramScene")
            guard active["currentProgramSceneName"]?.string == OBSProtocol.sceneName else { throw CheckError("App did not change program") }
            XCTAssertNil(obs.snapshot.lastWarning(language: .zhTW))
            let shot = try await observer.request("GetSourceScreenshot", ["sourceName": .string("AI Room 背景圖"),"imageFormat": .string("png"), "imageWidth": .number(640), "imageHeight": .number(360)])
            let value = try XCTUnwrap(shot["imageData"]?.string)
            let content = try XCTUnwrap(Data(base64Encoded:String(value.split(separator:",").last ?? "")))
            if content.count < 50000 { throw CheckError("Background image not loaded") }
            print("OBS_QA programChanged=true backgroundBytes=\(content.count)")
            try content.write(to:URL(fileURLWithPath:destination+".png"))
            let live = try await observer.request("GetRecordStatus")
            XCTAssertEqual(live["outputActive"]?.bool, true)
            let firstTurn = try XCTUnwrap(runner.requests.first)
            runner.release(firstTurn.id)
            try await waitFor("The simulated co-host line did not reach real OBS") {
                let input = try await observer.request("GetInputSettings", ["inputName": .string(OBSProtocol.chatInput)])
                return input["inputSettings"]?["text"]?.string?.contains("Desk QA471") == true
            }
            try await waitFor("No second turn to cancel") { runner.requests.count == 2 }
            let pendingLive = try XCTUnwrap(runner.requests.last)
            model.desk.chatDrafts[.codex] = "Fixture desk input"
            model.desk.submit(to: .codex)
            try await waitFor("No active desk request") { runner.requests.contains { $0.agent == .codex } }
            let pendingDesk = try XCTUnwrap(runner.requests.first { $0.agent == .codex })
            XCTAssertTrue(model.desk.isBusy(.codex))
            let duringDesk = try await observer.request("GetRecordStatus")
            XCTAssertEqual(duringDesk["outputActive"]?.bool, true)
            try await Task.sleep(for: .seconds(2))
            model.stopAll()
            model.stopAll()
            try await waitFor("AI Room did not confirm StopRecord") { !obs.showInProgress && obs.snapshot.outputStatus(language: .zhTW)?.contains("已停止") == true }
            try await waitFor("Workbench did not finish desk and live cleanup") { !model.activity.anythingRunning }
            XCTAssertEqual(Set(runner.cancellations), Set([pendingLive.id, pendingDesk.id]))
            XCTAssertEqual(runner.cancellations.count, 2)
            print("OBS_QA stopInvocations=2 liveCancels=\(runner.cancellations.filter { $0 == pendingLive.id }.count) deskCancels=\(runner.cancellations.filter { $0 == pendingDesk.id }.count)")
            XCTAssertNil(model.desk.activeTopic(for: .codex)?.sessionID)
            XCTAssertEqual(store.liveTurns, 1)
            XCTAssertTrue(store.liveRoom?.entries.last?.body.contains("直播結束") == true)
            XCTAssertNil(obs.snapshot.stopActions)
            var stopChecks = 0
            try await waitFor("OBS still reports that recording is active after AI Room's stop") {
                stopChecks += 1
                return try await observer.request("GetRecordStatus")["outputActive"]?.bool == false
            }
            let after = Set(try fm.contentsOfDirectory(atPath: directory.path)).subtracting(before)
            let videos = after.filter { ["mkv", "mp4", "mov"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
            let video = try XCTUnwrap(videos.sorted().first)
            let source = directory.appendingPathComponent(video)
            let ext = source.pathExtension
            let artifact = URL(fileURLWithPath: destination).appendingPathExtension(ext)
            try fm.copyItem(at: source, to: artifact)
            XCTAssertGreaterThan(try artifact.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 0)
            print("OBS_QA version=\(version) stopAll=true deskCancelled=true captionReceived=true recordStarted=true recordStopped=true stopChecks=\(stopChecks) artifactExtension=\(ext)")
        } catch {
            if model.activity.anythingRunning { model.stopAll() }
            if obs.showInProgress {
                try? await waitFor("cleanup") { !obs.showInProgress || obs.snapshot.stopActions != nil }
            }
            do { try await cleanup() }
            catch let cleanupError { throw CheckError("Recording check and cleanup failed. \(error.localizedDescription) / \(cleanupError.localizedDescription)") }
            throw error
        }
        try await cleanup()
        print("OBS_QA originalProfileAndCollectionRestored=true")
    }

    @MainActor
    private func waitFor(_ failure: String, _ ready: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !(try await ready()) {
            guard ContinuousClock.now < deadline else { throw CheckError(failure) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private struct CheckError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
