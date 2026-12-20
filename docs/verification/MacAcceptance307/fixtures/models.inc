        for (title,code) in [("Claude Code","LIME3071"),("Codex","MINT3072"),("DeepSeek","PEAR3073"),("Gemini","PLUM3074")] {
            try guardActive()
            if win.title != title {goto(title)}
            let values=win.staticTexts.matching(NSPredicate(format:"value BEGINSWITH %@",code))
            guard values.count==1, win.title==title else {try saveUI(code+"-missing");throw NSError(domain:"Expected one reply",code:218)}
            let value=try XCTUnwrap(values.firstMatch.value as? String)
            print("READ924",title,code,"length",value.utf8.count,"suffix",value.utf8.dropFirst(code.utf8.count).map{Int($0)}.prefix(5))
            XCTAssertTrue(value==code || value==code+"\n","Only exact code or a single trailing LF")
            XCTAssertEqual(win.textViews.firstMatch.value as? String ?? "","")
            try saveUI(code+"-read")
        }
