import SwiftUI
import XCTest
@testable import AIROOMNative

final class StorageLockContrastTests: XCTestCase {
    @MainActor
    func testMemoryOnlyLockStandsOutOnBothToolbarBackgrounds() {
        for scheme in [ColorScheme.light, .dark] {
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            func luminance(_ color: Color) -> Double {
                let rgb = color.resolve(in: environment)
                return 0.2126 * Double(rgb.linearRed)
                     + 0.7152 * Double(rgb.linearGreen)
                     + 0.0722 * Double(rgb.linearBlue)
            }
            let lock = luminance(StudioTheme.memoryOnlyLock(scheme))
            for surface in [StudioTheme.background(scheme), StudioTheme.surface(scheme)] {
                let background = luminance(surface)
                let contrast = (max(lock, background) + 0.05) / (min(lock, background) + 0.05)
                XCTAssertGreaterThanOrEqual(contrast, 3.0, "\(scheme) toolbar")
            }
        }
    }
}
