import Foundation

/// Puts AI Room's scene on air and confirms that it is the live program, never the preview.
/// `current` says whether the opening it works for still stands; it is asked after every wait.
@MainActor
struct OBSProgramScene {
    enum Outcome {
        case onAir
        /// The show stopped or the connection changed meanwhile: nothing to report.
        case abandoned
        case missing, unconfirmed
    }

    let client: any OBSControlClient

    func select(while current: () -> Bool) async -> Outcome {
        do {
            try await client.request("SetCurrentProgramScene", ["sceneName": .string(OBSProtocol.sceneName)])
            return current() ? .onAir : .abandoned
        } catch OBSError.timedOut {
            // A late switch may have succeeded. Never infer that from output status.
            // An OBS that wakes up can answer the lookup before it finishes the queued switch.
            return await confirm(while: current, allowSettling: true)
        } catch OBSError.sceneNotFound {
            return current() ? .missing : .abandoned
        } catch {
            return current() ? .unconfirmed : .abandoned
        }
    }

    /// Only a timed-out switch can leave a valid but stale program name.
    /// Keep the normal first lookup. Five 180 ms pauses leave room for replies
    /// inside a one-second grace period measured from the first stale answer.
    func confirm(while current: () -> Bool, allowSettling: Bool = false) async -> Outcome {
        let clock = ContinuousClock()
        var deadline: ContinuousClock.Instant?
        for _ in 0...(allowSettling ? 5 : 0) {
            var timeout: TimeInterval = 10
            if let deadline {
                guard clock.now.advanced(by: .milliseconds(180)) < deadline else { break }
                do { try await Task.sleep(for: .milliseconds(180)) }
                catch { return .abandoned }
                let remaining = clock.now.duration(to: deadline)
                guard remaining > .zero else { break }
                timeout = remaining / .seconds(1)
            }
            guard current() else { return .abandoned }
            let reply = try? await client.request("GetCurrentProgramScene", [:], timeout: timeout)
            guard current() else { return .abandoned }
            if let deadline, clock.now >= deadline { break }
            guard let scene = reply?["currentProgramSceneName"]?.string, !scene.isEmpty else { break }
            if scene == OBSProtocol.sceneName { return .onAir }
            if deadline == nil { deadline = clock.now.advanced(by: .seconds(1)) }
        }
        return .unconfirmed
    }
}
