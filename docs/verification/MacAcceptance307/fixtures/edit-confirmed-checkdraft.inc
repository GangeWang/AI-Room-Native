        guard win.title=="Claude Code",win.debugDescription.contains("只在記憶體") else {throw NSError(domain:"Need memory context",code:127)}
        let area=win.textViews.firstMatch
        let v=try XCTUnwrap(area.value as? String)
        guard v=="draft307" || v=="ｄｒａｆｔ３０７" else {throw NSError(domain:"Unexpected draft",code:180)}
        try saveUI("start")
        if win.debugDescription.contains("先完成選字"){
            try guardActive()
            app.typeKey(.return,modifierFlags:.command)
        }
        pause(1.8)
        try saveUI("confirmed")
        XCTAssertFalse(win.debugDescription.contains("先完成選字"))
        XCTAssertEqual(area.value as? String,v)
        XCTAssertTrue(win.debugDescription.contains("只在記憶體"))
        print("QA307 CONFIRMED",v)
        try guardActive()
        goto("設定與連接")
        try guardActive()
        goto("Claude Code")
        pause(0.6)
        try saveUI("revisited")
        XCTAssertEqual(win.textViews.firstMatch.value as? String,v)
        XCTAssertTrue(win.debugDescription.contains("只在記憶體"))
