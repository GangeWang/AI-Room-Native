
extension Review306ProbeTests {
    @MainActor
    func testWorkstationServicesHome() throws {
        let root = try temporaryRoot()
        let home = root.appendingPathComponent("injected")
        let exe = try program(root, #"""
        case "$HOME" in
          */injected) echo '{"loggedIn":true}' ;;
          *) echo '{"loggedIn":false}' ;;
        esac
        """#)
        let settings = NativeSettings(claudePath: exe.path)
        let runner = FakeCLIRunner([:])
        for (label, source) in [("empty", [:]), ("same", ["HOME": home.path]), ("different", ["HOME": root.appendingPathComponent("other").path])] {
            let s = WorkstationServices(runner: runner, stage: { SilentStage() }, broadcast: RecordingBroadcast(),
                                        home: home, environment: source)
            let result = s.accountProbe(.claude, settings)
            print("QA306 services \(label) \(result)")
            XCTAssertEqual(result,.authenticated)
        }
        let s = WorkstationServices(runner: runner, stage: { SilentStage() }, broadcast: RecordingBroadcast(), home: home)
        let result = s.accountProbe(.claude, settings)
        print("QA306 services default \(result)")
        XCTAssertEqual(result,.authenticated)
    }
}
