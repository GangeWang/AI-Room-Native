        if win.title != "Claude Code" {goto("Claude Code")}
        let field=win.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout:4))
        try saveUI("reopened")
        XCTAssertEqual(field.value as? String,"seed307")
        XCTAssertFalse(win.debugDescription.contains("只在記憶體"))
