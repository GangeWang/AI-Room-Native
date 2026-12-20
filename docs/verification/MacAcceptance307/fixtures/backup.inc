        try settings()
        guard named("立即備份").isEnabled else {throw NSError(domain:"Not ready",code:137)}
        button("立即備份")
        try accept("備份完成", "確定")
        try saveUI("manual")
        XCTAssertTrue(named("預覽").waitForExistence(timeout:6))
