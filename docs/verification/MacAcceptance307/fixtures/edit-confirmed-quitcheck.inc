        guard win.title=="Claude Code",win.debugDescription.contains("只在記憶體") else {throw NSError(domain:"Need memory context",code:127)}
        let area=win.textViews.firstMatch
        let v=try XCTUnwrap(area.value as? String)
        guard (v=="draft307" || v=="ｄｒａｆｔ３０７"),!win.debugDescription.contains("先完成選字") else {throw NSError(domain:"Unexpected draft",code:180)}
        try guardActive()
        if !app.debugDescription.contains("要結束 AIROOM 嗎"){
            let appMenu=app.menuBars.menuBarItems["AI Room Native"].firstMatch
            guard appMenu.waitForExistence(timeout:4) else {throw NSError(domain:"No app menu",code:250)}
            appMenu.click()
            let item=app.menuItems["Quit AI Room Native"].firstMatch
            guard item.waitForExistence(timeout:4) && item.isEnabled else {throw NSError(domain:"No quit item",code:251)}
            item.click()
            pause(1.5)
        }
        try saveUI("quit-warning")
        let desc=app.debugDescription
        guard desc.contains("要結束 AIROOM 嗎"),desc.contains("只在記憶體"),desc.contains("取消") else {throw NSError(domain:"Expected memory-only quit warning",code:121)}
        try guardActive()
        app.typeKey(.escape,modifierFlags:[])
        pause(1.2)
        try saveUI("cancelled-quit")
        XCTAssertFalse(app.debugDescription.contains("要結束 AIROOM 嗎"))
        XCTAssertTrue(win.debugDescription.contains("只在記憶體"))
        XCTAssertEqual(win.textViews.firstMatch.value as? String,v)
        print("QA307 QUIT CANCELLED",v)
