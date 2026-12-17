// Append only to the test file in an isolated checkout as described in Monitor.md.
extension CompositionShortcutTests {
    func testAppearance358() async throws {
        let model = try await fixture()
        let live = model.live
        live.startLiveShow()
        defer { live.stopLiveShow() }
        try await wait { !self.runner.requests.isEmpty }
        let directory = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["HOST_VISUAL_TEST"]))
        var rows = [
            "screen\tfield\tleft\ttop\twidth\theight\tbaseline\tfont\tpt\tintrinsicHeight\tusesSingleLineMode"
        ]
        for (language, code) in [(InterfaceLanguage.zhTW, "zh"), (.english, "en")] {
            model.preferences.setLanguage(language)
            XCTAssertEqual(live.language, language)
            live.liveAudienceName = code == "zh" ? "觀眾" : "Viewer"
            for dark in [false, true] {
                let scheme: ColorScheme = dark ? .dark : .light
                for width in [760, 1100] {
                    for sample in ["", "QAimeHost３ 你好"] {
                        live.liveHostDraft = sample
                        var reference = [String: [CGFloat]]()
                        for old in [true, false] {
                            let id =
                                "\(old ? "907" : "911")-\(code)-\(dark ? "dark" : "light")-\(width)-\(sample.isEmpty ? "empty" : "filled")"
                            let view =
                                old ? AnyView(PriorLiveRoomView(store: live)) : AnyView(LiveRoomView(store: live))
                            let window = mount(view.environment(\.colorScheme, scheme), model: model)
                            defer { window.close() }
                            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                            window.setContentSize(CGSize(width: width, height: 770))
                            let root = try XCTUnwrap(window.contentView)
                            try await Task.sleep(for: .milliseconds(65))
                            root.layoutSubtreeIfNeeded()
                            let fields = all(NSTextField.self, in: root).filter { $0.isEditable }
                            let targets =
                                code == "zh"
                                ? ["以主持人", "觀眾暱稱", "觀眾留言"] : ["Cut in as", "Viewer name", "Viewer comment"]
                            var bounds = CGRect.null
                            var frames = [CGRect]()
                            for (i, prefix) in targets.enumerated() {
                                let field = try XCTUnwrap(
                                    fields.first { $0.placeholderString?.hasPrefix(prefix) == true },
                                    "\(id) \(fields.map { $0.placeholderString ?? "-" })")
                                let rect = field.convert(field.bounds, to: root)
                                let top = root.isFlipped ? rect.minY : root.bounds.maxY - rect.maxY
                                let font = try XCTUnwrap(field.font)
                                let numbers = [
                                    rect.minX, top, rect.width, rect.height, field.firstBaselineOffsetFromTop,
                                ]
                                let name = ["host", "name", "viewer"][i]
                                rows.append(
                                    [id, name].joined(separator: "\t") + "\t"
                                        + numbers.map { String(format: "%.2f", Double($0)) }.joined(separator: "\t")
                                        + "\t\(font.fontName)\t\(font.pointSize)\t\(field.intrinsicContentSize.height)\t\(field.usesSingleLineMode)"
                                )
                                if old {
                                    reference[name] = numbers + [font.pointSize]
                                } else {
                                    let original = try XCTUnwrap(reference[name])
                                    for (n, v) in (numbers + [font.pointSize]).enumerated() {
                                        XCTAssertEqual(original[n], v, accuracy: 1, "\(id) \(name) index \(n)")
                                    }
                                }
                                if i == 0 { XCTAssertEqual(field.stringValue, sample) }
                                frames.append(rect)
                                bounds = bounds.union(rect)
                            }
                            XCTAssertFalse(frames[0].intersects(frames[1]))
                            XCTAssertFalse(frames[0].intersects(frames[2]))
                            XCTAssertEqual(frames[0].minX, frames[1].minX, accuracy: 1)
                            XCTAssertLessThanOrEqual(abs(frames[0].height - frames[2].height), 1)
                            let area = root.bounds.intersection(bounds.insetBy(dx: -110, dy: -10)).integral
                            let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: area))
                            root.cacheDisplay(in: area, to: bitmap)
                            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                            try png.write(to: directory.appendingPathComponent(id + ".png"))
                        }
                    }
                }
            }
        }
        try (rows.joined(separator: "\n") + "\n").write(
            to: directory.appendingPathComponent("visual.tsv"), atomically: true, encoding: .utf8)
    }
}
