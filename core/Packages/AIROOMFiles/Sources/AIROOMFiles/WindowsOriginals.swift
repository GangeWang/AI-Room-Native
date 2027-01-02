#if os(Windows)
import Foundation
import WinSDK

/// The original survives under a second name until the exchange can be
/// verified. Its proof is independent of the new file's preparation receipt.
enum WindowsOriginals {
    typealias Proof = OriginalRetention.Proof
    typealias Handle = WorkspaceRoot.Handle

    static func proof(_ file: HANDLE, at url: URL, digest: WorkspacePreparation.StreamDigest?) throws -> Proof {
        var info = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(file, &info) else { throw WindowsFileCalls.failure() }
        guard info.nNumberOfLinks == 1 else { throw WindowsOriginalKept(path: url.path, reason: .links) }
        let revision = try WindowsRemoval.Revision(file)
        return try Proof(id: WindowsFileID(handle: file), created: revision.created, modified: revision.modified,
                         attributes: revision.attributes, access: WindowsUndoMetadata.Access(file).descriptor,
                         streams: WindowsDownload.inventory(url, file: file, digest: digest))
    }

    private static func capture(_ target: URL, snapshot: URL, digest: WorkspacePreparation.StreamDigest?) throws -> Proof {
        let current = try WorkspaceRoot.required(target)
        guard try WorkspaceRoot.same(current, WorkspaceRoot.required(snapshot)) else {
            throw WorkspaceFileError.conflict([target.path])
        }
        return try withExtendedLifetime(current) { try proof($0.value, at: target, digest: digest) }
    }

    /// ReplaceFileW keeps the owner's ACL and merges the original streams.
    /// Even on the normal path, never unlink a name without checking the old
    /// entry, its complete bytes and the installed entry under pinned handles.
    static func exchange(_ file: URL, for prepared: URL, expected: URL, replacement: URL,
                         path: String, preparation: WorkspacePreparation?) throws {
        let ledger = preparation?.originals
        let prior = try capture(file, snapshot: expected, digest: ledger?.digest)
        let installed = try withExtendedLifetime(WorkspaceRoot.required(prepared)) { try WindowsFileID(handle: $0.value) }
        if let preparation {
            guard let pending = try preparation.pending(), pending.receipt.name == prepared.lastPathComponent,
                  pending.receipt.matches(installed.entry(kind: .regular, fileSystem: nil, legacyIndex: nil)),
                  pending.source.path.utf8.elementsEqual(replacement.path.utf8) else {
                throw WorkspaceFileError.recoveryRequired(prepared.path)
            }
        }
        let item = try ledger?.begin(prior, path: path, snapshot: expected, installed: installed)
        let retained = item?.location(for: file) ?? file.deletingLastPathComponent().appendingPathComponent(".airoom-\(UUID())")
        func finish() throws {
            if let item { try ledger?.finish(item) }
        }
        do {
            if let item { try ledger?.requireActive(item) }
            guard try TransactionFiles().entry(at: retained) == nil else { throw WorkspaceFileError.conflict([retained.path]) }
            try WorkspaceRoot.native(file).withCString(encodedAs: UTF16.self) { old in
                try WorkspaceRoot.native(prepared).withCString(encodedAs: UTF16.self) { new in
                    try WorkspaceRoot.native(retained).withCString(encodedAs: UTF16.self) { kept in
                        guard ReplaceFileW(old, new, kept, 0, nil, nil) else { throw WindowsFileCalls.failure() }
                    }
                }
            }
        } catch {
            let failure = error
            do {
                // ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 may have displaced the
                // original. Restore only its own handle, never overwrite a newcomer.
                if let old = try WorkspaceRoot.open(retained, removing: true) {
                    try verify(old, at: retained, proof: prior, snapshot: expected, digest: ledger?.digest)
                    try WindowsRemoval.move(old.value, to: file)
                }
                try finish()
            } catch { throw WorkspaceFileError.recoveryRequired(retained.path) }
            throw failure
        }
        do {
            let old = try WorkspaceRoot.open(retained, removing: true)
            guard let old else { throw WorkspaceFileError.missing(retained.path) }
            if let item { try ledger?.requireActive(item) }
            try verify(old, at: retained, proof: prior, snapshot: expected, digest: ledger?.digest)
            try retire(old, installed: installed, at: file, replacement: replacement, prior: prior, digest: ledger?.digest,
                       reverse: item?.receipt.slot.hasPrefix("after-") == true)
            try finish()
        } catch { throw WorkspaceFileError.recoveryRequired(retained.path) }
    }

    private static func verify(_ held: Handle, at url: URL, proof expected: Proof, snapshot: URL,
                               digest: WorkspacePreparation.StreamDigest?, exchange: Bool = true) throws {
        let actual = try proof(held.value, at: url, digest: digest)
        // ReplaceFileW can set Archive on *both* names. Allow only this
        // transition (Normal stands for no bits), never a removed attribute
        // or a flag change on an entry held for deletion.
        var archived = expected
        if exchange { archived.attributes = (expected.attributes & ~DWORD(FILE_ATTRIBUTE_NORMAL)) | DWORD(FILE_ATTRIBUTE_ARCHIVE) }
        guard try WorkspaceRoot.same(held, WorkspaceRoot.required(snapshot)),
              actual == expected || actual == archived else {
            throw WorkspaceFileError.recoveryRequired(url.path)
        }
    }

    private static func retire(_ held: Handle, installed: WindowsFileID, at target: URL,
                               replacement: URL, prior: Proof, digest: WorkspacePreparation.StreamDigest?,
                               reverse: Bool, checking: Bool = false) throws {
        guard let current = try WorkspaceRoot.open(target, restoringDate: reverse) else {
            throw WorkspaceFileError.missing(target.path)
        }
        let saved = try WorkspaceRoot.required(replacement)
        try withExtendedLifetime(current) {
            let actual = try proof(current.value, at: target, digest: digest)
            let sameAccess = try actual.access == prior.access ||
                WindowsUndoMetadata.Access.equivalentInSameFolder(held.value, current.value)
            guard actual.id == installed, actual.created == prior.created, actual.streams == prior.streams,
                  sameAccess,
                  (actual.attributes ^ prior.attributes) & WindowsUndoMetadata.preserved == 0,
                  try WorkspaceRoot.same(current, saved) else {
                throw WorkspaceFileError.conflict([target.path])
            }
            guard !checking else { return }
            // The stream merge performed by ReplaceFileW can advance the
            // last-write timestamp. Set it only on the verified installation,
            // after the merge and before retiring the rollback backup.
            if reverse { try WindowsUndoMetadata.restoreWriteTime(from: saved.value, to: current.value) }
            try WindowsRemoval.remove(held.value)
        }
    }

    /// On automatic recovery a pending deletion can return the very same
    /// entry. On manual acceptance its frozen version must suffice for undo.
    /// A stopped exchange still goes through the ordinary reverse write.
    static func settle(_ item: OriginalRetention.Item, target: URL, ledger: OriginalRetention,
                       restoring: Bool, checking: Bool) throws -> Bool {
        let retained = item.location(for: target)
        do {
            try ledger.requireActive(item)
            let prior = item.receipt.original
            guard let held = try WorkspaceRoot.open(retained, removing: true) else {
                // Before the rename or after verified retirement. Never
                // search the workspace for a different, similar name.
                if let file = try WorkspaceRoot.open(target) {
                    let id = try withExtendedLifetime(file) { try WindowsFileID(handle: $0.value) }
                    guard id == prior.id || id == item.receipt.installed else { throw WorkspaceFileError.conflict([target.path]) }
                } else if item.replacement != nil { throw WorkspaceFileError.missing(target.path) }
                if !checking { try ledger.finish(item) }
                return false
            }
            try verify(held, at: retained, proof: prior, snapshot: item.snapshot, digest: ledger.digest,
                       exchange: item.receipt.installed != nil)
            // A stop inside a failing ReplaceFileW can leave the old
            // entry displaced and no replacement installed yet.
            if restoring, item.receipt.slot.hasPrefix("before-"), try WorkspaceRoot.open(target) == nil {
                if !checking {
                    try WindowsRemoval.move(held.value, to: target)
                    try ledger.finish(item)
                }
                return true
            }
            if let installed = item.receipt.installed, let replacement = item.replacement {
                try retire(held, installed: installed, at: target, replacement: replacement,
                           prior: prior, digest: ledger.digest, reverse: item.receipt.slot.hasPrefix("after-"), checking: checking)
            } else {
                guard !restoring, try WorkspaceRoot.open(target) == nil else { throw WorkspaceFileError.conflict([target.path]) }
                let saved = try WorkspaceRoot.required(item.snapshot)
                try WindowsUndoMetadata.verify(held.value, at: retained, against: saved.value, at: item.snapshot,
                                               originalAccess: WindowsUndoMetadata.Access(held.value))
                if !checking { try WindowsRemoval.remove(held.value) }
            }
            if !checking { try ledger.finish(item) }
            return false
        } catch { throw WorkspaceFileError.recoveryRequired(retained.path) }
    }
}
#endif
