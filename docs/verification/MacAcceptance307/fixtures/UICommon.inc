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

        let original = inputID(TISCopyCurrentKeyboardInputSource().takeRetainedValue())
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("AIROOM-355-__LABEL__-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        print("CAPTURE355="+dir.path)
        defer {print("RESTORED_INPUT355",inputID(TISCopyCurrentKeyboardInputSource().takeRetainedValue())==original,original)}
        func saveUI(_ label:String) throws {
            try guardActive()
            try Data(app.debugDescription.utf8).write(to:dir.appendingPathComponent(label+".txt"))
        }
        func named(_ title:String) -> XCUIElement {
            win.buttons.matching(NSPredicate(format:"label == %@ OR title == %@",title,title)).firstMatch
        }
        func settings() throws {
            try guardActive()
            if win.title != "設定與連接" {goto("設定與連接")}
            let group=win.radioButtons["資料與備份"]
            guard group.waitForExistence(timeout:4) else {try saveUI("no-data-tab");throw NSError(domain:"Missing data tab",code:127)}
            group.click()
            pause(0.5)
            try saveUI("settings")
        }
        func accept(_ expected:String, _ action:String) throws {
            try guardActive()
            // #413 moved informational notices into the workbench. Preserve the
            // original sheet path for build 1024 and for real restore decisions.
            let dismiss = win.buttons["workbench.notice.dismiss"]
            if action == "確定", dismiss.waitForExistence(timeout: 1) {
                guard win.debugDescription.contains(expected), dismiss.isEnabled else {
                    throw NSError(domain:"Unexpected workbench notice",code:125)
                }
                try saveUI("notice-"+expected)
                dismiss.click()
                pause(0.85)
                return
            }
            let sheet = win.sheets.firstMatch
            guard sheet.waitForExistence(timeout:5),sheet.debugDescription.contains(expected),sheet.buttons[action].exists else {
                try saveUI("unexpected-modal")
                throw NSError(domain:"Unexpected sheet "+expected,code:126)
            }
            try saveUI("modal-"+expected)
            sheet.buttons[action].click()
            pause(0.85)
        }
