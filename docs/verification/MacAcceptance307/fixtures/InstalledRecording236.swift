import Foundation
import XCTest
import AIROOMCore
import AIROOMAppleStage
@testable import AIROOMNative

final class InstalledRecording236: XCTestCase {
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
            try Data("ready".utf8).write(to:URL(fileURLWithPath:destination+".ready"))
            try await waitFor("Installed app did not start local recording") {
                try await observer.request("GetRecordStatus")["outputActive"]?.bool == true
            }
            guard try await observer.request("GetStreamStatus")["outputActive"]?.bool == false else { throw CheckError("Unexpected stream") }
            guard try await observer.request("GetInputSettings", ["inputName": .string(OBSProtocol.topicInput)])["inputSettings"]?["text"]?.string?.contains("QA236") == true else { throw CheckError("Test topic missing") }
            ownedRecording = true
            let active = try await observer.request("GetCurrentProgramScene")
            guard active["currentProgramSceneName"]?.string == OBSProtocol.sceneName else { throw CheckError("App did not change program") }
            let shot = try await observer.request("GetSourceScreenshot", ["sourceName": .string("AI Room 背景圖"),"imageFormat": .string("png"), "imageWidth": .number(640), "imageHeight": .number(360)])
            let value = try XCTUnwrap(shot["imageData"]?.string)
            let content = try XCTUnwrap(Data(base64Encoded:String(value.split(separator:",").last ?? "")))
            if content.count < 50000 { throw CheckError("Background image not loaded") }
            print("OBS_QA programChanged=true backgroundBytes=\(content.count)")
            try content.write(to:URL(fileURLWithPath:destination+".png"))
            let live = try await observer.request("GetRecordStatus")
            XCTAssertEqual(live["outputActive"]?.bool, true)
            try await waitFor("No caption from the installed app") {
                let reply=try await observer.request("GetInputSettings", ["inputName":.string(OBSProtocol.chatInput)])
                return reply["inputSettings"]?["text"]?.string?.contains("fixture") == true
            }
            try Data("caption".utf8).write(to:URL(fileURLWithPath:destination+".caption"))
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
            print("OBS_QA version=\(version) installed=true captionReceived=true recordStarted=true recordStopped=true stopChecks=\(stopChecks) artifactExtension=\(ext)")
        } catch {
            do { try await cleanup() }
            catch let cleanupError { throw CheckError("Recording check and cleanup failed. \(error.localizedDescription) / \(cleanupError.localizedDescription)") }
            throw error
        }
        try await cleanup()
        print("OBS_QA originalProfileAndCollectionRestored=true")
    }

    @MainActor
    private func waitFor(_ failure: String, _ ready: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(155)
        while !(try await ready()) {
            guard ContinuousClock.now < deadline else { throw CheckError(failure) }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    private struct CheckError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
