import AIROOMHostKit
import AIROOMWindowsStorage
import Foundation

/// The .NET app's data, looked at and brought over before anything is opened.
@MainActor
struct OldAppCalls {
    let old: OldWindowsData?

    private struct Folder: Decodable { let root: String }
    private struct Look: Encodable { let found: Bool, isUnfinished: Bool, isNew: Bool }

    func destination(_ path: String) throws -> URL {
        do { return try OldWindowsData.destination(path, outside: old) }
        catch OldWindowsDataError.destinationInUse { throw HostError("folderHasData") }
    }

    func add(to session: HostSession, lock: @escaping (URL) throws -> Void) {
        session.preparations.onAsk("oldApp.look") { (with: Folder) in
            let root = try destination(with.root)
            return Look(found: old?.exists ?? false, isUnfinished: OldWindowsData.isUnfinished(in: root),
                        isNew: try OldWindowsData.isNew(root))
        }
        // The old folder may be gone by now. Then the only way on is a new start.
        session.preparations.onAsk("oldApp.abandon") { (with: Folder) in
            let root = try destination(with.root)
            try lock(root)
            do { return try OldWindowsData.abandon(in: root)?.path }
            catch OldWindowsDataError.destinationInUse { throw HostError("folderHasData") }
        }
        session.preparations.onAsk("oldApp.bring") { [weak session] (with: Folder) in
            guard let old else { throw HostError("oldAppMissing") }
            let root = try destination(with.root)
            try lock(root)
            do { return try old.bring(into: root) { session?.say("oldApp.step", $0) } }
            catch OldWindowsDataError.unreadable(let what) { throw HostError("oldAppUnreadable", what) }
            catch OldWindowsDataError.incomplete(let part) { throw HostError("oldAppIncomplete", part) }
            catch OldWindowsDataError.changedMeanwhile { throw HostError("oldAppRunning") }
            catch OldWindowsDataError.destinationInUse { throw HostError("folderHasData") }
        }
    }
}
