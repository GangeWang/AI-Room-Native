import Foundation
import XCTest
@testable import AIROOMCore

/// The record and the decisions on every system. Folders are numbers here; the
/// real files are exercised in WindowsDeepSeekLeaseTests.
final class DeepSeekLeaseTests: XCTestCase {
    private struct Folder: Codable, Equatable { let volume, number: UInt64 }
    private typealias Rules = DeepSeekCopyLease<Folder>
    private let copy = "ad1-0123456789abcdef"
    private let own = Folder(volume: .max, number: 1 << 60 + 1), other = Folder(volume: .max, number: 7)

    func testOnlyTheRecordedFolderIsEverMovedOrErased() {
        let places: [Rules.Place] = [.vacant, .folder(own), .folder(other), .other, .unreadable(.denied)]
        for record in [Rules.Record.unused, .made(own), .damaged] {
            for slot in places {
                for aside in places {
                    let step = Rules.next(record, slot: slot, aside: aside), at = "\(record) \(slot) \(aside)"
                    switch step {
                    case .moveAside(let folder):
                        XCTAssertEqual(folder, own, at)
                        XCTAssertTrue(record == .made(own) && slot == .folder(own) && aside == .vacant, at)
                    case .erase(let folder):
                        XCTAssertEqual(folder, own, at)
                        XCTAssertTrue(record == .made(own) && aside == .folder(own), at)
                    case .free: XCTAssertTrue(record != .damaged && slot == .vacant && aside == .vacant, at)
                    case .keep: break
                    }
                }
            }
        }
    }

    func testWhatCannotBeProvenIsKeptWithItsReasonAndPlace() {
        func check(_ record: Rules.Record, _ slot: Rules.Place, aside: Rules.Place = .vacant,
                   _ issue: DeepSeekCopyIssue, _ spot: Rules.Spot, line: UInt = #line) {
            XCTAssertEqual(Rules.next(record, slot: slot, aside: aside), .keep(issue, spot), line: line)
        }
        check(.unused, .folder(other), .noRecord, .slot)
        check(.made(own), .folder(other), .replaced, .slot)
        for record in [Rules.Record.unused, .made(own)] {
            check(record, .other, .notAFolder, .slot)
            check(record, .unreadable(.denied), .denied, .slot)
            check(record, .folder(own), aside: .unreadable(.busy), .busy, .aside)
        }
        // Nothing says who made these, even if they are empty.
        check(.unused, .vacant, aside: .folder(other), .noRecord, .aside)
        for slot in [Rules.Place.vacant, .folder(own), .folder(other)] {
            check(.made(own), slot, aside: .folder(other), .replaced, .aside)
            check(.made(own), slot, aside: .other, .notAFolder, .aside)
        }
        check(.damaged, .folder(own), .damagedRecord, .slot)
        check(.damaged, .vacant, aside: .folder(own), .damagedRecord, .aside)
        check(.damaged, .vacant, .damagedRecord, .record)
        // Ours goes first, also when somebody else has the slot by now.
        XCTAssertEqual(Rules.next(.made(own), slot: .folder(other), aside: .folder(own)), .erase(own))
    }

    func testAChangedRecordIsDamagedAndTheOriginalSurvivesARoundTrip() throws {
        let bytes = try Rules.encode(own, name: copy)
        XCTAssertLessThan(bytes.count, Rules.limit / 2)
        XCTAssertEqual(Rules.decode(bytes, name: copy), .made(own))
        XCTAssertEqual(Rules.decode(Data(), name: copy), .unused)
        for index in bytes.indices {
            for bit in 0..<8 {
                var changed = bytes
                changed[index] ^= 1 << bit
                XCTAssertEqual(Rules.decode(changed, name: copy), .damaged, "\(index)/\(bit)")
            }
            if index > 0 { XCTAssertEqual(Rules.decode(bytes.prefix(index), name: copy), .damaged, "\(index)") }
        }
        XCTAssertEqual(Rules.decode(bytes + Data([32]), name: copy), .damaged)
        XCTAssertEqual(Rules.decode(bytes + Data(repeating: 32, count: Rules.limit), name: copy), .damaged)
        XCTAssertEqual(Rules.decode(bytes, name: "ad2-0123456789abcdef"), .damaged)
        // A later format has to be left alone by this one, even with a matching checksum.
        let text = String(decoding: bytes, as: UTF8.self)
        let start = try XCTUnwrap(text.range(of: "{\"body\":")), end = try XCTUnwrap(text.range(of: ",\"checksum\""))
        let body = text[start.upperBound..<end.lowerBound].replacingOccurrences(of: "lease-v1", with: "lease-v2")
        let sum = ContentHash.sha256(Data(body.utf8)).base64EncodedString()
        XCTAssertEqual(Rules.decode(Data("{\"body\":\(body),\"checksum\":\"\(sum)\"}".utf8), name: copy), .damaged)
    }

    func testTheRecordNamesOnlyTheHashedCopy() throws {
        let member = MemberID(rawValue: "m-private-name"), folder = URL(fileURLWithPath: "/owner/secret-project", isDirectory: true)
        let copy = "ad3-" + DeepSeekHarness.copyKey(member: member, folder: folder)
        XCTAssertTrue(DeepSeekCopyNames.isCopy(copy))
        let texts = [String(decoding: try Rules.encode(own, name: copy), as: UTF8.self),
                     DeepSeekCopyNames.lease(copy), DeepSeekCopyNames.aside(copy)]
        for text in texts {
            for word in ["secret", "owner", "private", "session"] { XCTAssertFalse(text.contains(word), text) }
        }
    }

    func testOnlyNamesThatARunGivesAreAccepted() {
        let key = "0123456789abcdef"
        let slots = ["airoom-readonly-dsh-", "ad-", "ax-"] + (1...16).map { "ad\($0)-" }
        for slot in slots {
            let copy = slot + key
            XCTAssertTrue(DeepSeekCopyNames.isCopy(copy), copy)
            XCTAssertEqual(DeepSeekCopyNames.copy(ofLease: DeepSeekCopyNames.lease(copy)), copy)
            XCTAssertEqual(DeepSeekCopyNames.copy(ofAside: DeepSeekCopyNames.aside(copy)), copy)
            XCTAssertTrue(DeepSeekCopyNames.copyPrefixes.contains { copy.hasPrefix($0) }, copy)
        }
        let foreign = [".airoom-dsh-v2-0.json", "airoom-dsh-slot-0123456789abcdef", "ad0-" + key, "ad17-" + key, "ad01-" + key,
                       "ar-" + key, "airoom-readonly-" + key, "AD-" + key, "ad-0123456789ABCDEF", "ad-0123456789abcde",
                       "ad-0123456789abcdef0", "ad-0123456789abcdeg", "ad-\u{FF10}123456789abcdef", "ad-" + key + "\n", "ad-", "-" + key, key, ""]
        for name in foreign {
            XCTAssertFalse(DeepSeekCopyNames.isCopy(name), name)
            XCTAssertNil(DeepSeekCopyNames.copy(ofLease: DeepSeekCopyNames.lease(name)), name)
            XCTAssertNil(DeepSeekCopyNames.copy(ofLease: name), name)
            XCTAssertNil(DeepSeekCopyNames.copy(ofAside: DeepSeekCopyNames.aside(name)), name)
        }
    }

    // MARK: Interruptions

    /// The disk as the adapter changes it, one step at a time, with an end at any of them.
    private final class Disk {
        struct Crash: Error {}
        struct Item {
            let folder: Folder
            var files = 0, foreign = false
            /// Goes away with the process that made it.
            var isNew = false
        }
        var record: Data?, slot: Item?, aside: Item?
        var steps = Int.max, before: (() -> Void)?
        private var made: UInt64 = 100
        private let name: String
        init(_ name: String) { self.name = name }

        func step(_ change: () throws -> Void) throws {
            before?()
            guard steps > 0 else {
                if slot?.isNew == true { slot = nil }
                if aside?.isNew == true { aside = nil }
                throw Crash()
            }
            steps -= 1
            try change()
        }

        private func place(_ item: Item?) -> Rules.Place { item.map { .folder($0.folder) } ?? .vacant }

        func settle() throws -> Bool {
            if record == nil { try step { record = Data() } }
            for _ in 0..<3 {
                switch Rules.next(Rules.decode(record ?? Data(), name: name), slot: place(slot), aside: place(aside)) {
                case .free: return true
                case .keep: return false
                case .moveAside(let own):
                    try step { XCTAssertEqual(slot?.folder, own); (slot, aside) = (nil, slot) }
                case .erase(let own):
                    while (aside?.files ?? 0) > 0 { try step { aside?.files -= 1 } }
                    try step { XCTAssertEqual(aside?.folder, own); XCTAssertEqual(aside?.foreign, false); aside = nil }
                }
            }
            XCTFail("never settles")
            return false
        }

        /// One whole request at this slot. False: it has to use another one.
        func run() throws -> Bool {
            guard try settle() else { return false }
            made += 1
            let own = Folder(volume: 1, number: made)
            try step { aside = Item(folder: own, isNew: true) }
            try step { record = try Rules.encode(own, name: name) }
            // A rename that never replaces what is there.
            var taken = false
            try step { if slot == nil { (slot, aside) = (aside, nil) } else { taken = true } }
            if taken { (aside, record) = (nil, nil); return false }
            try step { slot?.isNew = false }
            for _ in 0..<3 { try step { slot?.files += 1 } }
            for _ in 0..<3 { try step { slot?.files -= 1 } }
            try step { slot = nil }
            try step { record = nil }
            return true
        }
    }

    func testEveryPairOfInterruptionsIsFinishedByTheNextRequest() throws {
        var crashes = 0
        for first in 0..<40 {
            for second in 0..<40 {
                let disk = Disk(copy)
                for steps in [first, second] {
                    disk.steps = steps
                    do { _ = try disk.run() } catch is Disk.Crash { crashes += 1 }
                }
                disk.steps = .max
                XCTAssertTrue(try disk.run(), "\(first)/\(second)")
                XCTAssertTrue(disk.record == nil && disk.slot == nil && disk.aside == nil, "\(first)/\(second)")
            }
        }
        XCTAssertGreaterThan(crashes, 400)
    }

    func testAForeignFolderInTheSlotSurvivesEveryInterruption() throws {
        for moment in 0..<14 {
            for crash in 0..<14 {
                let disk = Disk(copy), foreign = Folder(volume: 1, number: 9)
                var count = 0, arrived = false
                disk.before = {
                    if count == moment, disk.slot == nil {
                        disk.slot = .init(folder: foreign, files: 2, foreign: true)
                        arrived = true
                    }
                    count += 1
                }
                disk.steps = crash
                _ = try? disk.run()
                disk.steps = .max
                guard arrived else { continue }
                for _ in 0..<2 { XCTAssertFalse(try disk.run()) }
                XCTAssertEqual(disk.slot?.folder, foreign, "\(moment)/\(crash)")
                XCTAssertEqual(disk.slot?.files, 2, "\(moment)/\(crash)")
                XCTAssertNil(disk.aside, "\(moment)/\(crash)")
            }
        }
    }
}
