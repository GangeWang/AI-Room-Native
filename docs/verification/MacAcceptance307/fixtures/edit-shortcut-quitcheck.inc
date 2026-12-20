        guard win.title=="Claude Code",win.debugDescription.contains("只在記憶體") else {throw NSError(domain:"Need memory context",code:127)}
        let area=win.textViews.firstMatch
        let v=try XCTUnwrap(area.value as? String)
        guard (v=="draft307" || v=="ｄｒａｆｔ３０７"),!win.debugDescription.contains("先完成選字") else {throw NSError(domain:"Unexpected draft",code:180)}
        try guardActive()
        func prompt(_ title: String) throws -> Bool {
            try guardActive()
            app.typeKey("q",modifierFlags:.command)
            for n in 1...20 {
                pause(0.25)
                let desc=app.debugDescription
                if desc.contains("要結束 AIROOM 嗎") && desc.contains("只在記憶體") && desc.contains("取消") {
                    print("QUIT307 WARNING",title,n)
                    try saveUI(title+"-alert")
                    return true
                }
            }
            try saveUI(title+"-no-warning")
            print("QUIT307 NO WARNING",title)
            return false
        }
        var presented=try prompt("current")
        if !presented {
            let originalSource=TISCopyCurrentKeyboardInputSource().takeRetainedValue()
            let ascii=TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
            let change=inputID(originalSource) != inputID(ascii)
            if change {XCTAssertEqual(TISSelectInputSource(ascii),noErr);pause(0.4)}
            defer {if change {XCTAssertEqual(TISSelectInputSource(originalSource),noErr);pause(0.3)}}
            if !app.debugDescription.contains("要結束 AIROOM 嗎") {
                presented=try prompt("ascii")
            } else {
                print("QUIT307 late warning")
                presented=true
            }
        }
        guard presented else {throw NSError(domain:"No quit dialog after controlled retry",code:197)}
        try guardActive()
        app.typeKey(.escape,modifierFlags:[])
        pause(1.2)
        try saveUI("cancelled-quit")
        XCTAssertFalse(app.debugDescription.contains("要結束 AIROOM 嗎"))
        XCTAssertTrue(win.debugDescription.contains("只在記憶體"))
        XCTAssertEqual(win.textViews.firstMatch.value as? String,v)
        print("QA307 QUIT CANCELLED",v)
