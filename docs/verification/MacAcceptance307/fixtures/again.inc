        func previewAndPrepare() throws {
            try settings()
            XCTAssertFalse(named("立即備份").isEnabled)
            guard win.buttons["預覽"].waitForExistence(timeout:4) else {try saveUI("no-preview"); throw NSError(domain:"No preview",code:112)}
            let candidates=win.buttons.matching(NSPredicate(format:"label == %@","預覽"))
            let description=win.debugDescription
            guard candidates.count==2, description.contains("恢復前自動備份 · 24 bytes"),description.contains("手動備份 · 3 KB") else {throw NSError(domain:"Expected manual and unverified copies",code:166)}
            let manual = win.staticTexts.matching(NSPredicate(format:"value BEGINSWITH %@","手動備份")).firstMatch
            let preview = candidates.element(boundBy:1)
            guard manual.exists && abs(preview.frame.midY-manual.frame.midY)<20 else {throw NSError(domain:"Wrong preview",code:164)}
            preview.click()
            pause(0.6)
            try saveUI("preview")
            guard named("恢復這份備份…").waitForExistence(timeout:5) else {throw NSError(domain:"No restore action",code:144)}
            let action=named("恢復這份備份…")
            if action.frame.maxY > win.frame.maxY - 24 || !action.isHittable {
                let previewButton=win.buttons.matching(NSPredicate(format:"label == %@","預覽")).firstMatch
                previewButton.hover()
                previewButton.scroll(byDeltaX:0, deltaY:-240)
                pause(0.65)
            }
            try saveUI("visible")
            guard win.frame.contains(action.frame) && action.isHittable else {throw NSError(domain:"Restore not fully in view",code:181)}
            button("恢復這份備份…")
            try accept("目前的資料會先自動備份","先備份目前資料，再恢復")
            guard win.debugDescription.contains("目前存檔無法驗證"),named("繼續覆蓋目前資料").isEnabled else {
                try saveUI("before-choice")
                throw NSError(domain:"Expected unverified synthetic file",code:145)
            }
            try saveUI("choice")
        }

        try previewAndPrepare()
        guard win.debugDescription.contains("繼續後會覆蓋目前存檔") else {throw NSError(domain:"Wrong file",code:191)}
        button("繼續覆蓋目前資料")
        try accept("資料替換完成","確定")
        try saveUI("accepted")
        if win.title != "Claude Code" { goto("Claude Code") }
        let field=win.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout:4))
        try saveUI("restored")
        XCTAssertEqual(field.value as? String,"seed307")
