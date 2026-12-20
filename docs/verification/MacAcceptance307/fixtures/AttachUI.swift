import AppKit
import XCTest
import Carbon

@MainActor final class Acceptance313UI: XCTestCase {
    let url = URL(fileURLWithPath: "/Applications/AI Room Native.app", isDirectory:true)
    let pid: pid_t = __PID__

    func testInstalledApp() throws {
        continueAfterFailure = false
        let interruption = addUIInterruptionMonitor(withDescription: "Stop on unexpected UI") { _ in
            XCTFail("Unexpected system dialog. Leave it for the user.")
            return true
        }
        defer { removeUIInterruptionMonitor(interruption) }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier:"dev.airoom.native")
        guard running.count == 1, running[0].processIdentifier == pid else { XCTFail("Unexpected app instance"); return }
        let app = XCUIApplication(url: url)
        guard app.state != .notRunning else { XCTFail("Expected a running instance"); return }
        let win = app.windows.firstMatch
        guard win.waitForExistence(timeout: 8) else { XCTFail("Window not available"); return }
        func snapshot(_ label: String) {
            print("QA313-START-"+label)
            print(win.debugDescription)
            print("QA313-END-"+label)
        }
        func point(_ x: Double, _ y: Double) -> XCUICoordinate {
            win.coordinate(withNormalizedOffset: CGVector(dx: x / win.frame.width, dy: y / win.frame.height))
        }
        func pause(_ t: TimeInterval = 0.6) {
            RunLoop.current.run(until: Date().addingTimeInterval(t))
        }
        func inputID(_ s: TISInputSource) -> String {
            guard let value=TISGetInputSourceProperty(s,kTISPropertyInputSourceID) else {return "?"}
            return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
        }
        func enter(_ text: String, replace: Bool = true) {
            let original=TISCopyCurrentKeyboardInputSource().takeRetainedValue()
            let ascii=TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
            let changed=inputID(original) != inputID(ascii)
            if changed {
                guard TISSelectInputSource(ascii)==noErr else { XCTFail("Could not select Latin keyboard"); return }
                pause(0.2)
            }
            defer {
                if changed { XCTAssertEqual(TISSelectInputSource(original),noErr); pause(0.1) }
                print("INPUT RESTORED",inputID(TISCopyCurrentKeyboardInputSource().takeRetainedValue())==inputID(original))
            }
            if replace { app.typeKey("a",modifierFlags:.command) }
            for c in text {
                if c == " " { app.typeKey(.space,modifierFlags:[]) }
                else { app.typeKey(XCUIKeyboardKey(rawValue:String(c)),modifierFlags:[]) }
            }
        }
        func button(_ label:String) {
            let b=win.buttons.matching(NSPredicate(format:"label == %@ OR title == %@",label,label)).firstMatch
            guard b.waitForExistence(timeout:3),b.isEnabled else {snapshot("missing-button");XCTFail("not enabled: "+label);return}
            b.click();pause(0.55)
        }
        func click(_ x:Double,_ y:Double) { point(x,y).click();pause(0.5) }
        func page(_ title:String) {
            guard win.title == title else {XCTFail("Expected "+title+" but saw "+win.title);return}
        }
        func goto(_ title:String) {
            let target=win.outlines.staticTexts.matching(NSPredicate(format:"value == %@",title)).firstMatch
            guard target.waitForExistence(timeout:3) else { XCTFail("Sidebar "+title);return }
            target.click()
            pause(0.65)
            page(title)
        }
        __BODY__
    }
}
