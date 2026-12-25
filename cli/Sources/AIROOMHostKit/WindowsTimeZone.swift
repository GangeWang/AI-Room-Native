#if os(Windows)
import Foundation
import WinSDK

/// Foundation asks Windows for the time zone by a name that Windows translates ("台北標準時間"), and
/// knows only the English ones. On any other Windows it counts in GMT, and what is due at 9:00
/// comes hours late. The zone also has a key that is the same in every language.
/// `Calendar.current` follows this; `Date.formatted` does not and has to be given a time zone.
package enum WindowsTimeZone {
    /// Before anything reads the clock. A zone changed while the program runs counts from the next start.
    package static func adopt() { if let zone = current { NSTimeZone.default = zone } }

    static var current: TimeZone? {
        var zone = DYNAMIC_TIME_ZONE_INFORMATION()
        guard GetDynamicTimeZoneInformation(&zone) != DWORD.max else { return nil }
        let key = withUnsafeBytes(of: &zone.TimeZoneKeyName) { Array($0.bindMemory(to: UInt16.self).prefix { $0 != 0 }) }
        return identifier(of: key).flatMap(TimeZone.init(identifier:))
    }

    /// Windows' own table (icu.dll, since Windows 10 1903), which gets new zones with its updates.
    static func identifier(of key: [UInt16]) -> String? {
        typealias Convert = @convention(c) (UnsafePointer<UInt16>, Int32, UnsafePointer<CChar>?, UnsafeMutablePointer<UInt16>, Int32, UnsafeMutablePointer<Int32>) -> Int32
        guard !key.isEmpty,
              let icu = "icu.dll".withCString(encodedAs: UTF16.self, { LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32)) }),
              let function = GetProcAddress(icu, "ucal_getTimeZoneIDForWindowsID") else { return nil }
        var name = [UInt16](repeating: 0, count: 128), status: Int32 = 0
        let length = unsafeBitCast(function, to: Convert.self)(key, Int32(key.count), nil, &name, Int32(name.count), &status)
        guard status <= 0, length > 0, length <= name.count else { return nil }
        return String(decoding: name.prefix(Int(length)), as: UTF16.self)
    }
}
#endif
