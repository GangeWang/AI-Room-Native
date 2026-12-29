#if os(Windows)
import AIROOMFiles
import Foundation

package enum WindowsDeskRestoreFailure: Error {
    case noRecord, topicChanged, sourceChanged, copyChanged
}

/// A topic keeps its UUID when the owner changes folders. Bind both halves
/// of a discard to the same source and the same generation of working copy.
package struct WindowsDeskRecycleContext: Codable, Equatable, Sendable {
    private typealias IO = WindowsRecycleFiles
    private typealias Failure = WindowsDeskRestoreFailure

    private struct Owner: Codable, Equatable, Sendable {
        let topic: UUID
        let agent: String
        let lastMessage: UUID?
        let personal: Bool
        let pathHash: String
        let source: IO.Stamp
        let stage, work, baseline, round: IO.Stamp?
    }

    private let owner: Owner?
    private let retainedMarker: IO.Stamp?
    package enum ManualReason: String, Codable, Sendable { case missingSource, incompleteCopy }
    // Absent in older receipts. A manual recovery must never become an
    // automatic restore just because the old path has since reappeared.
    package private(set) var manualReason: ManualReason?

    private static func source(_ agent: MemberID, folder: String, root: URL) throws -> URL {
        if folder.isEmpty {
            let name = agent.handle
            guard PathRules.windows.isPlainName(name) else { throw Failure.sourceChanged }
            return root.appendingPathComponent("desk/members", isDirectory: true)
                .appendingPathComponent(name, isDirectory: true).appendingPathComponent("home", isDirectory: true)
        }
        guard let (drive, _) = PathRules.windows.rooted(folder), !drive.hasPrefix("//") else {
            throw Failure.sourceChanged
        }
        return URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
    }

    /// Keep the selected slot pinned during the decision. Never inspect a
    /// child before checking its parent. Absence is different from an error.
    private static func withSlot<T>(_ parent: URL, under root: URL, topic: UUID, _ body: (URL?, IO.Stamp?) throws -> T) throws -> T {
        let files = TransactionFiles()
        guard try files.entry(at: parent) != nil else { return try body(nil, nil) }
        return try IO.withDirectory(parent, under: root) { _ in
            let folder = try WorkspacePaths.resolve(parent, topic)
            guard try files.entry(at: folder) != nil else { return try body(nil, nil) }
            return try IO.withDirectory(folder, under: root) { stamp in try body(folder, stamp) }
        }
    }

    private static func child(_ name: String, in folder: URL?, under root: URL) throws -> IO.Stamp? {
        guard let folder else { return nil }
        let location = folder.appendingPathComponent(name, isDirectory: true)
        guard try TransactionFiles().entry(at: location) != nil else { return nil }
        return try IO.withDirectory(location, under: root) { $0 }
    }

    static func capture(_ topic: DeskWorkspace.RecycleOwner, root: URL, explicitDiscard: Bool = false,
                        identify: (URL, URL) throws -> WindowsRecycleFiles.Stamp = { folder, parent in
                            try WindowsRecycleFiles.withDirectory(folder, under: parent) { $0 }
                        }) throws -> Self {
        let directory = root.appendingPathComponent("desk", isDirectory: true)
        return try IO.withDirectory(directory, under: root) { _ in
            let stage = try withSlot(directory.appendingPathComponent("copies"), under: root, topic: topic.id) { folder, stamp in
                (stamp, try child("work", in: folder, under: root), try child("baseline", in: folder, under: root))
            }
            let round = try withSlot(directory.appendingPathComponent("rounds"), under: root, topic: topic.id) { _, stamp in stamp }
            let selected: IO.Stamp
            let source: URL
            do {
                source = try Self.source(topic.agent, folder: topic.workFolder, root: root)
                selected = try identify(source, topic.workFolder.isEmpty ? root : source.deletingLastPathComponent())
            }
            catch {
                // Only the external source determines eligibility for automatic
                // restore. All private slots above still have to be trustworthy.
                guard explicitDiscard, !topic.workFolder.isEmpty, IO.failure(error) != .busy else { throw error }
                return Self(owner: nil, retainedMarker: nil, manualReason: .missingSource)
            }
            if explicitDiscard, !topic.workFolder.isEmpty, stage.0 != nil, stage.1 == nil || stage.2 == nil {
                return Self(owner: nil, retainedMarker: nil, manualReason: .incompleteCopy)
            }
            let owner = Owner(topic: topic.id, agent: topic.agent.rawValue, lastMessage: topic.lastMessage,
                              personal: topic.workFolder.isEmpty, pathHash: ContentHash.sha256Hex(Data(source.path.utf8)),
                              source: selected, stage: stage.0, work: stage.1,
                              baseline: stage.2, round: round)
            return Self(owner: owner, retainedMarker: nil)
        }
    }

    /// These snapshots have been detached from any live undo operation.
    /// Restoring a marked UUID folder is safe only with its original marker.
    static func inactiveSnapshot(_ folder: URL, root: URL) throws -> Self? {
        let rounds = root.appendingPathComponent("desk/rounds", isDirectory: true)
        guard PathRules.windows.isSame(folder.deletingLastPathComponent().path, rounds.path) else { return nil }
        if WorkspaceRecyclePolicy.retained(folder.lastPathComponent) { return Self(owner: nil, retainedMarker: nil) }
        return try IO.withDirectory(folder, under: root) { _ in
            let marker = folder.appendingPathComponent("retained")
            guard let entry = try TransactionFiles().entry(at: marker) else { return nil }
            guard entry.kind == .regular else { throw IO.Failure.unsafe }
            return Self(owner: nil, retainedMarker: try IO.identity(of: marker))
        }
    }

    static func inactive(marker: WindowsRecycleFiles.Stamp?) -> Self {
        Self(owner: nil, retainedMarker: marker)
    }

    /// The caller supplies the current saved conversations and a freshly
    /// validated bin item. File operations remain inside the identity checks.
    package static func restoring(_ item: WorkspaceRecycleBin.Item, root: URL, archive: SavedState,
                                  perform: () throws -> Void) throws -> UUID? {
        let desk = root.appendingPathComponent("desk", isDirectory: true)
        let rules = PathRules.windows
        guard let relative = rules.relative(item.original.path.replacingOccurrences(of: "\\", with: "/"),
                                            to: desk.path.replacingOccurrences(of: "\\", with: "/")) else {
            try perform()
            return nil
        }
        let parts = rules.names(in: relative)
        guard (2...3).contains(parts.count), ["copies", "rounds"].contains(parts[0]),
              let context = item.deskContext, context.manualReason == nil else { throw Failure.noRecord }
        let snapshot = parts[0] == "rounds"
        guard let owner = context.owner else {
            guard snapshot, parts.count == 2 else { throw Failure.noRecord }
            if !WorkspaceRecyclePolicy.retained(item.original.lastPathComponent) {
                guard let mark = context.retainedMarker,
                      try IO.withDirectory(item.location, under: root, { _ in
                          try IO.identity(of: item.location.appendingPathComponent("retained")) == mark
                      }) else { throw Failure.noRecord }
            }
            try perform()
            return nil
        }
        let matches = archive.conversations.filter { $0.id == owner.topic }
        guard matches.count == 1, let topic = matches.first, topic.agent.rawValue == owner.agent,
              topic.messages.last?.id == owner.lastMessage else { throw Failure.topicChanged }
        let source = try source(topic.agent, folder: topic.workFolder, root: root)
        let sourceRoot = topic.workFolder.isEmpty ? root : source.deletingLastPathComponent()
        guard topic.workFolder.isEmpty == owner.personal, ContentHash.sha256Hex(Data(source.path.utf8)) == owner.pathHash,
              (try? IO.withDirectory(source, under: sourceRoot) { $0 }) == owner.source else { throw Failure.sourceChanged }
        try IO.withDirectory(source, under: sourceRoot) { current in
            guard current == owner.source else { throw Failure.sourceChanged }
            try IO.withDirectory(desk, under: root) { _ in
                let parent = desk.appendingPathComponent(parts[0], isDirectory: true)
                try IO.withDirectory(parent, under: root) { _ in
                    let target = parent.appendingPathComponent(parts[1], isDirectory: true)
                    if parts.count == 2 {
                        let current = try WorkspacePaths.resolve(parent, owner.topic)
                        guard try TransactionFiles().entry(at: current) == nil else { throw IO.Failure.occupied }
                    }
                    guard try WorkspacePaths.identifier(of: target) == owner.topic else { throw Failure.topicChanged }
                    if parts.count == 2 {
                        try IO.withDirectory(item.location, under: root) { saved in
                            guard saved == (snapshot ? owner.round : owner.stage) else { throw Failure.copyChanged }
                            if !snapshot {
                                guard try child("work", in: item.location, under: root) == owner.work,
                                      try child("baseline", in: item.location, under: root) == owner.baseline else { throw Failure.copyChanged }
                            }
                        }
                    }
                    try withSlot(desk.appendingPathComponent("copies"), under: root, topic: owner.topic) { folder, stage in
                        if snapshot || parts.count == 3 {
                            guard stage == owner.stage, try child("work", in: folder, under: root) == owner.work,
                                  try child("baseline", in: folder, under: root) == owner.baseline,
                                  owner.personal ? stage == nil : stage != nil else { throw Failure.copyChanged }
                        } else {
                            guard !owner.personal else { throw Failure.copyChanged }
                        }
                        try withSlot(desk.appendingPathComponent("rounds"), under: root, topic: owner.topic) { _, round in
                            if !snapshot, let round, round != owner.round { throw Failure.copyChanged }
                            if parts.count == 3, snapshot, round != owner.round { throw Failure.copyChanged }
                            try perform()
                        }
                    }
                }
            }
        }
        return owner.topic
    }
}
#endif
