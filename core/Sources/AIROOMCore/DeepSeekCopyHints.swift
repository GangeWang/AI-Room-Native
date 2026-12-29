import Foundation

/// A bounded index of the alternate working directories used by dsh.
/// The Windows adapter supplies a checked snapshot and compare-and-replace.
struct DeepSeekCopyHints {
    struct Snapshot {
        let bytes: Data?
        let save: (Data) throws -> Void
    }

    private struct Record: Codable {
        let tag: Data
        let slot: UInt32
        let day: Int
        let binding: Data
    }

    private struct Page: Codable {
        let index: Int
        var overflow: Bool
        var rows: [Record]
    }

    private struct Envelope: Codable {
        let format: String
        let page: Page
        let checksum: Data
    }

    static let pages = 64, perPage = 16, lifetime = 30
    private static let format = "airoom-dsh-v2"
    private let today: Int
    private let open: (String) throws -> Snapshot

    init(now: Date, open: @escaping (String) throws -> Snapshot) {
        today = Int(now.timeIntervalSince1970 / 86_400)
        self.open = open
    }

    private func encode(_ page: Page) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let hash = ContentHash.sha256(try encoder.encode(page))
        let data = try encoder.encode(Envelope(format: Self.format, page: page, checksum: hash))
        guard data.count <= 4096 else { throw SessionUnavailable() }
        return data
    }

    private func checked(_ data: Data?, at index: Int) throws -> Page {
        guard let data else { return Page(index: index, overflow: false, rows: []) }
        guard (1...4096).contains(data.count) else { throw SessionUnavailable() }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        let page = envelope.page
        guard envelope.format == Self.format, page.index == index, (1...Self.perPage).contains(page.rows.count),
              page.overflow || page.rows.count < Self.perPage,
              Set(page.rows.map(\.tag)).count == page.rows.count,
              page.rows.allSatisfy({ $0.tag.count == 16 && $0.binding.count == 32 && $0.slot > 0
                  && $0.day >= 0 && $0.day <= today }),
              try encode(page) == data else { throw SessionUnavailable() }
        return page
    }

    /// A lookup never writes. A successful alternate session may renew its hint
    /// once per UTC day. Only the page being saved loses expired rows.
    func route(_ session: String, scope: String, save: UInt32? = nil) throws -> UInt32 {
        let tag = ContentHash.sha256(Data(session.utf8)).prefix(16)
        func binding(_ slot: UInt32) -> Data {
            ContentHash.sha256(Data((scope + "\0" + session + "\0" + String(slot)).utf8))
        }
        var free: (Snapshot, Page)?
        for offset in 0..<Self.pages {
            let index = (Int(tag[0]) + offset) % Self.pages
            let snapshot = try open(".airoom-dsh-v2-\(index).json")
            var page = try checked(snapshot.bytes, at: index)
            if let row = page.rows.first(where: { $0.tag == tag }) {
                guard row.binding == binding(row.slot), today - row.day < Self.lifetime else { throw SessionUnavailable() }
                guard save == row.slot, row.day != today else { return row.slot }
                page.rows.removeAll { $0.tag == tag }
                free = (snapshot, page)
                break
            }
            page.rows.removeAll { today - $0.day >= Self.lifetime }
            if free == nil, page.rows.count < Self.perPage { free = (snapshot, page) }
            // Keep probing past a formerly full page even if old rows have
            // expired. Later pages can still contain this session.
            if !page.overflow { break }
        }
        guard let save, save != 0 else { return 0 }
        guard let (snapshot, available) = free else { throw SessionUnavailable() }
        var page = available
        page.rows.removeAll { today - $0.day >= Self.lifetime }
        page.rows.append(Record(tag: tag, slot: save, day: today, binding: binding(save)))
        if page.rows.count == Self.perPage { page.overflow = true }
        try snapshot.save(encode(page))
        return save
    }
}
