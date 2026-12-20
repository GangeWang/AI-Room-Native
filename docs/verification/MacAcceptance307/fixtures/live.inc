let target=running[0]
        if !target.isTerminated && app.state != .notRunning { app.activate() }
        pause(0.5)
        if !target.isActive && !target.isTerminated && app.state != .notRunning {
            app.activate()
            pause(0.45)
        }
        func guardActive() throws {
            for _ in 0..<16 {
                if target.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {return}
                pause(0.25)
            }
            if !target.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                throw NSError(domain:"Unexpected focus",code:87)
            }
        }
        try guardActive()

        let oldID = inputID(TISCopyCurrentKeyboardInputSource().takeRetainedValue())
        defer { print("RESTORED_INPUT355",inputID(TISCopyCurrentKeyboardInputSource().takeRetainedValue())==oldID,oldID) }
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("AIROOM-355-__LABEL__-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        print("CAPTURE355="+dir.path)
        func store(_ label: String) throws {
            try guardActive()
            try Data(app.debugDescription.utf8).write(to:dir.appendingPathComponent(label+".txt"))
        }
        func named(_ title:String) -> XCUIElement {
            win.buttons.matching(NSPredicate(format:"label == %@ OR title == %@",title,title)).firstMatch
        }
        if win.title != "直播間" {goto("直播間")}
        try guardActive()
        guard win.title == "直播間" && win.textFields.matching(NSPredicate(format:"value == %@", "QA236")).firstMatch.exists else {
            snapshot("bad-show")
            throw NSError(domain:"Synthetic show not selected",code:120)
        }
        try store("ready")
        guard named("開始直播").isEnabled else {throw NSError(domain:"not ready",code:121)}
        button("開始直播")
        guard named("停止直播").waitForExistence(timeout:16) else {
            try store("failure")
            throw NSError(domain:"Did not reach local live state",code:122)
        }
        pause(8)
        try store("live")
        try guardActive()
        if named("停止直播").exists { button("停止直播") }
        XCTAssertTrue(named("開始直播").waitForExistence(timeout:18))
        pause(2.0)
        try store("stopped")
        print("QA236_LOCAL_OBS_DONE")
