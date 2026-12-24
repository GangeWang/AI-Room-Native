import Foundation

public enum MemberPersona {
    public static func names(in archive: SavedState) -> [MemberID: String] {
        Dictionary(archive.members.map { ($0.agent, archive.memberName($0.agent)) }, uniquingKeysWith: { first, _ in first })
    }

    /// The member's memory and life settings, as sent with their persona.
    public static func profile(for agent: MemberID, in archive: SavedState) -> String {
        guard let card = archive.members.first(where: { $0.agent == agent }) else { return "" }
        // Several members can run on one program: each must know which one they are.
        let identity = "【名字】你在 AIROOM 裡的名字是「\(card.name)」，由 \(card.executor.rawValue) 執行；自我介紹時用這個名字。"
        let profile = card.profile(team: archive.members, ownerName: archive.settings.ownerName)
        return profile.isEmpty ? identity : identity + "\n" + profile
    }

    /// Persona plus profile for work steps (reviews, plans, reports).
    public static func workPersona(for agent: MemberID, in archive: SavedState) -> String {
        guard let card = archive.members.first(where: { $0.agent == agent }) else { return "" }
        return MemberLife.workPersona(card, profile: profile(for: agent, in: archive))
    }
}
