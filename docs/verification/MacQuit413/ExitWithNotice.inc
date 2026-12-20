        func quitFromMenu() throws {
            try guardActive()
            let menu=app.menuBars.menuBarItems["AI Room Native"].firstMatch
            guard menu.waitForExistence(timeout:4) else {throw NSError(domain:"No app menu",code:250)}
            menu.click()
            let quit=app.menuItems["Quit AI Room Native"].firstMatch
            guard quit.waitForExistence(timeout:4),quit.isEnabled else {throw NSError(domain:"No enabled quit item",code:251)}
            quit.click()
        }
        func quitFromKeyboard() throws {
            let saved = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
            let latin = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
            let change = inputID(saved) != inputID(latin)
            if change {
                guard TISSelectInputSource(latin) == noErr else {throw NSError(domain:"Cannot switch input",code:252)}
                pause(0.4)
            }
            defer { if change { XCTAssertEqual(TISSelectInputSource(saved),noErr); pause(0.4) } }
            try guardActive()
            app.typeKey("q",modifierFlags:.command)
        }
        func expectNotice(_ expected: String) throws {
            let ok = win.buttons["workbench.notice.dismiss"]
            guard ok.waitForExistence(timeout:5), !win.sheets.firstMatch.exists,
                  ok.isEnabled,win.debugDescription.contains(expected) else {
                try saveUI("unrecognized-notice")
                throw NSError(domain:"Expected in-window notice",code:253)
            }
            try saveUI("notice")
        }
        func checkExit() throws {
            for _ in 0..<40 { if target.isTerminated { break }; pause(0.2) }
            guard target.isTerminated else { try saveUI("blocked");throw NSError(domain:"Blocked exit",code:254) }
            print("PASS413 quit")
        }
        // Choose a fresh test home for each case. "load" requires an unreadable synthetic file.
        let scenario = "__SCENARIO__"
        let action = "__ACTION__"
        guard ["load", "saved"].contains(scenario), ["key", "menu"].contains(action) else {
            throw NSError(domain: "Select the case before building", code: 270)
        }
        if scenario == "saved" {
            try settings()
            guard named("立即備份").isEnabled else { throw NSError(domain:"Backup disabled",code:20) }
            button("立即備份")
            try expectNotice("備份完成")
        } else {
            try expectNotice("無法解密本機資料，已停止寫入")
        }
        for title in ["開始新對話", "設定…", "檢查更新…"] {
            let item=app.menuItems[title].firstMatch
            XCTAssertTrue(item.exists)
            XCTAssertFalse(item.isEnabled)
            print("QA413 menu",title,item.exists,item.exists && item.isEnabled)
        }
        if action == "key" { try quitFromKeyboard() } else { try quitFromMenu() }
        try checkExit()
