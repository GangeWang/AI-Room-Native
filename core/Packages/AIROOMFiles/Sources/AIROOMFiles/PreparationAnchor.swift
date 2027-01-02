import Foundation
#if os(Linux)
import CFileBirth
import Glibc
#elseif os(macOS)
import Darwin
#endif

/// POSIX device numbers can change on remount. Bind a sibling to the open
/// parent and file, not just the project root (which can contain other mounts).
struct PreparationAnchor: Codable {
    struct Birth: Codable, Equatable {
        let seconds: Int64
        let nanos: Int64
    }

    let volumeUUID: String?
    let parentNumber: UInt64
    let parentBirth: Birth
    let fileBirth: Birth
    let copiedBirth: Birth?

    #if !os(Windows)
    private static func birth(_ descriptor: Int32, _ info: stat) -> Birth? {
        #if os(Linux)
        var value = AIROOMDirectoryInfo()
        guard airoom_open_birth(descriptor, &value) == 0 else { return nil }
        let result = Birth(seconds: value.seconds, nanos: Int64(value.nanoseconds))
        #else
        let result = Birth(seconds: Int64(info.st_birthtimespec.tv_sec), nanos: Int64(info.st_birthtimespec.tv_nsec))
        #endif
        return result.seconds == 0 && result.nanos == 0 ? nil : result
    }

    #if os(macOS)
    private static func volume(_ fd: Int32) -> String? {
        var info = statfs()
        guard fstatfs(fd, &info) == 0 else { return nil }
        let path = withUnsafeBytes(of: info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let mount = URL(fileURLWithPath: path, isDirectory: true)
        return try? mount.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }
    #endif

    static func read(parent: Int32, file: Int32, info: stat, source: stat) -> Self? {
        var folder = stat()
        guard fstat(parent, &folder) == 0, folder.st_dev == info.st_dev,
              let directory = birth(parent, folder), let created = birth(file, info) else { return nil }
        #if os(macOS)
        let uuid = volume(parent)
        // COPYFILE_STAT can move the birth time back to the source mtime.
        // Record that possibility BEFORE copying, never learn it from the candidate.
        let copied = Birth(seconds: Int64(source.st_mtimespec.tv_sec), nanos: Int64(source.st_mtimespec.tv_nsec))
        #else
        let uuid: String? = nil
        let copied: Birth? = nil
        #endif
        return Self(volumeUUID: uuid, parentNumber: UInt64(folder.st_ino), parentBirth: directory,
                    fileBirth: created, copiedBirth: copied)
    }

    func matches(_ actual: Self, sameDevice: Bool, complete: Bool) -> Bool {
        guard parentNumber == actual.parentNumber, parentBirth == actual.parentBirth,
              volumeUUID == actual.volumeUUID else { return false }
        #if os(macOS)
        if !sameDevice && volumeUUID == nil { return false }
        #endif
        if fileBirth == actual.fileBirth { return true }
        // Only a complete copy can carry the new timestamp. The caller also
        // compares the pinned source and destination bytes before removal.
        return complete && copiedBirth == actual.fileBirth && copiedBirth == actual.copiedBirth
    }
    #endif
}
