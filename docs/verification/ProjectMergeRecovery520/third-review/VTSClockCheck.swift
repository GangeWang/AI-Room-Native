import Foundation

private actor SimulatedPorts {
    var open = false
    var steps = 0

    func start() { open = true }
    func read(_ port: Int) -> Bool { port == 8001 || open }
    func advance() { steps += 1 }
}

@main struct VTSClockCheck {
    static func main() async throws {
        for delayMS in [0, 50] {
            for repeatID in 1...10 {
                let ports = SimulatedPorts()
                let launcher = VTubeStudioLauncher(isListening: { await ports.read($0) }, launch: { _ in
                    Task {
                        if delayMS > 0 {
                            do { try await Task.sleep(nanoseconds: UInt64(delayMS) * 1_000_000) }
                            catch { return }
                        }
                        await ports.start()
                    }
                }, sleep: { _ in await ports.advance(); await Task.yield() })
                let start = DispatchTime.now().uptimeNanoseconds
                var result = "ok"
                do {
                    let started = try await launcher.start(ports: [8001, 8002], app: URL(fileURLWithPath: "/unused"))
                    precondition(started == [8002])
                } catch VTubeStudioLauncher.Failure.portNeverOpened(8002) {
                    result = "timeout"
                }
                let took = (DispatchTime.now().uptimeNanoseconds - start) / 1000
                print(delayMS, repeatID, result, await ports.steps, took)
            }
        }
    }
}
