        func previewAndPrepare() throws {
            try settings()
            XCTAssertFalse(named("立即備份").isEnabled)
            guard win.buttons["預覽"].waitForExistence(timeout:4) else {try saveUI("no-preview"); throw NSError(domain:"No preview",code:112)}
            guard win.buttons.matching(NSPredicate(format:"label == %@", "預覽")).count == 1,
                  win.debugDescription.contains("手動備份") else { throw NSError(domain:"manual only",code:301) }
            if !named("恢復這份備份…").exists { button("預覽") }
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

        if win.sheets.firstMatch.exists || win.buttons["workbench.notice.dismiss"].exists {
            try accept("無法解密本機資料，已停止寫入","確定")
        }
        try previewAndPrepare()
        button("取消")
        try accept("已取消","確定")
        goto("Claude Code")
        try guardActive()
        let area=win.textViews.firstMatch
        area.click()
        try guardActive()
        enter("draft307",replace:true)
        pause(1.35)
        try saveUI("memory")
        let value=area.value as? String ?? ""
        XCTAssertTrue(value=="draft307" || value=="ｄｒａｆｔ３０７")
        XCTAssertTrue(win.debugDescription.contains("只在記憶體"))
