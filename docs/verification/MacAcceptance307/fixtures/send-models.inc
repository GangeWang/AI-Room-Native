        for (title,code) in [("Claude Code","LIME3071"),("Codex","MINT3072"),("DeepSeek","PEAR3073"),("Gemini","PLUM3074")] {
            try guardActive()
            if win.title != title {goto(title)}
            let text="Synthetic local test. Please reply with only "+code+". Do not open files or use tools."
            let draft=win.textViews.firstMatch
            try saveUI(code+"-before")
            if (draft.value as? String)==text {
                guard win.title==title && named("傳送").isEnabled else {throw NSError(domain:"wrong active member",code:193)}
                try guardActive()
                button("傳送")
                try saveUI(code+"-sent")
            }
            let exact=win.staticTexts.matching(NSPredicate(format:"value == %@ OR value == %@",code,code+"\n")).firstMatch
            let received=exact.waitForExistence(timeout:80)
            try saveUI(code+"-reply")
            let raw=win.debugDescription
            let matches=raw.split(separator:"\n").filter{$0.contains("StaticText,") && ($0.contains("value: "+code+",") || $0.hasSuffix("value: "+code))}
            print("GUI924",title,code,received,matches.count)
            guard received && win.staticTexts.matching(NSPredicate(format:"value == %@ OR value == %@",code,code+"\n")).count == 1 && win.title==title && (draft.value as? String ?? "").isEmpty else {throw NSError(domain:"Expected one exact echo",code:194)}
        }
