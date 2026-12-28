#if os(Windows)
import Foundation
import WinSDK

/// Windows translates the display name ("台北標準時間"). Use the stable
/// registry key for calendar rules, and Windows' actual offset for the clock.
package struct WindowsTimeZone: Equatable {
    let key: String
    let secondsFromGMT: Int
    let daylightDisabled: Bool

    init(key: String, secondsFromGMT: Int, daylightDisabled: Bool = false) {
        self.key = key
        self.secondsFromGMT = secondsFromGMT
        self.daylightDisabled = daylightDisabled
    }

    init?(_ info: DYNAMIC_TIME_ZONE_INFORMATION, period: DWORD) {
        guard period != DWORD.max else { return nil }
        var name = info.TimeZoneKeyName
        let key = withUnsafeBytes(of: &name) {
            String(decoding: $0.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
        }
        let disabled = info.DynamicDaylightTimeDisabled != 0
        let daylight = !disabled && period == DWORD(TIME_ZONE_ID_DAYLIGHT)
        let adjustment = daylight ? info.DaylightBias : info.StandardBias
        self.init(key: key, secondsFromGMT: -60 * (Int(info.Bias) + Int(adjustment)), daylightDisabled: disabled)
    }

    private static var system: Self? {
        var info = DYNAMIC_TIME_ZONE_INFORMATION()
        let period = GetDynamicTimeZoneInformation(&info)
        return Self(info, period: period)
    }

    static var current: TimeZone? { system?.zone(at: .now) }

    /// The Swift 6.4 Windows bridge to CFTimeZone traps for some valid ICU
    /// names. Do not send those identifiers to NSTimeZone.default. A missing
    /// mapping or stale time-zone data must not silently put the user in GMT.
    func zone(at date: Date) -> TimeZone? {
        if !daylightDisabled, let id = Self.identifier(of: Array(key.utf16)),
           !["Etc/UTC", "Asia/Qyzylorda", "Europe/Volgograd", "America/Whitehorse"].contains(id),
           let named = TimeZone(identifier: id), named.secondsFromGMT(for: date) == secondsFromGMT {
            return named
        }
        return TimeZone(secondsFromGMT: secondsFromGMT)
    }

    func adopt(at date: Date) {
        if let zone = zone(at: date) { NSTimeZone.default = zone }
    }

    /// Install before the host greets the client. For zones without a usable
    /// name, a fixed offset is good only until the next Windows clock change.
    @MainActor
    package static func adopt() -> Task<Void, Never> {
        var previous = system
        previous?.adopt(at: .now)
        return Task {
            while !Task.isCancelled {
                let seconds = 60 - Date.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard let next = system else { continue }
                let now = Date.now
                if next != previous || NSTimeZone.default.secondsFromGMT(for: now) != next.secondsFromGMT {
                    next.adopt(at: now)
                    previous = next
                }
            }
        }
    }

    /// Windows' own table (icu.dll, since Windows 10 1903).
    static func identifier(of key: [UInt16]) -> String? {
        typealias Convert = @convention(c) (UnsafePointer<UInt16>, Int32, UnsafePointer<CChar>?, UnsafeMutablePointer<UInt16>, Int32, UnsafeMutablePointer<Int32>) -> Int32
        guard !key.isEmpty,
              let icu = "icu.dll".withCString(encodedAs: UTF16.self, { LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32)) })
        else { return nil }
        defer { FreeLibrary(icu) }
        guard let function = GetProcAddress(icu, "ucal_getTimeZoneIDForWindowsID") else { return nil }
        var name = [UInt16](repeating: 0, count: 128), status: Int32 = 0
        let length = unsafeBitCast(function, to: Convert.self)(key, Int32(key.count), nil, &name, Int32(name.count), &status)
        guard status <= 0, length > 0, length <= name.count else { return nil }
        return String(decoding: name.prefix(Int(length)), as: UTF16.self)
    }
}
#endif
