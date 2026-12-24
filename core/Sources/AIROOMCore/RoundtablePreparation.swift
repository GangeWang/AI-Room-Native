import Foundation

/// Assemble the entire independent round before launching its first member.
/// Picked bytes have not been committed yet. Retries use the encrypted store.
struct RoundtablePreparation {
    struct Request {
        let agent: MemberID
        let readsFiles: Bool
        let prompt: String
    }

    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ language: InterfaceLanguage, _ chinese: String, _ english: String) {
            errorDescription = language == .english ? english : chinese
        }
    }

    private let requests: [Request]
    private let language: InterfaceLanguage
    let binaries: [ChatAttachment]

    init(topic: RoundtableTopic, archive: SavedState, store: LocalStateStore?, picked: [PickedMaterial] = []) throws {
        let language = archive.settings.language
        self.language = language
        let binaries = topic.attachments.filter { $0.kind != .text }
        self.binaries = binaries
        var material = topic
        var texts: [(ChatAttachment, Data)] = []
        for item in topic.attachments where item.kind == .text {
            let data: Data
            do {
                if let file = picked.first(where: { $0.attachment.id == item.id }) {
                    data = file.data
                } else if let store {
                    data = try store.loadAttachment(id: item.id)
                } else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                guard String(data: data, encoding: .utf8) != nil else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
            } catch {
                throw Problem(language, "無法讀取文字檔「\(item.fileName)」。請重新附上或還原檔案後再試。",
                              "Could not read “\(item.fileName)”. Reattach or restore it and try again.")
            }
            texts.append((item, data))
        }
        let inline = AttachmentPolicy.inlineResult(texts, policy: .wholeFiles)
        guard inline.omittedNames.isEmpty else {
            let names = inline.omittedNames.joined(separator: language == .english ? ", " : "、")
            throw Problem(language, "文字附件合計上限為 20,000 字，無法完整附上「\(names)」。請縮短或移除部分附件。",
                          "Text attachments exceed 20,000 characters. Shorten or remove files to include: \(names).")
        }
        if !inline.text.isEmpty { material.material += "\n\n" + inline.text }
        requests = try topic.pendingPreparations.compactMap { id in
            guard let member = archive.members.first(where: { $0.agent == id }) else { return nil }
            let reads = member.executor.acceptsFiles
            let prompt = RoundtableFlow.preparePrompt(material, member: member, ownerName: archive.settings.ownerName,
                                                      team: archive.members, withheld: reads ? [] : binaries)
            try Self.validate(prompt, language: language)
            return Request(agent: id, readsFiles: reads, prompt: prompt)
        }
    }

    /// The workspace notice is known only after the asynchronous directory survey.
    /// Check it once for the whole group, without cutting the end off any member's prompt.
    func requests(withFolderNote note: String) throws -> [Request] {
        guard !note.isEmpty else { return requests }
        return try requests.map { request in
            let prompt = request.prompt + "\n\n" + note
            try Self.validate(prompt, language: language)
            return Request(agent: request.agent, readsFiles: request.readsFiles, prompt: prompt)
        }
    }

    /// Text attachments exactly as the members got them during preparation, read
    /// back for the peer review step (which receives no files). Each file keeps
    /// its own name and body, so the review can size them one by one; a file that
    /// no longer loads is named in `missing` instead of failing the review.
    static func inlineTexts(of topic: RoundtableTopic, store: LocalStateStore?)
        -> (files: [(name: String, text: String)], missing: [String]) {
        let items = topic.attachments.filter { $0.kind == .text }
        guard !items.isEmpty else { return ([], []) }
        guard let store else { return ([], items.map(\.fileName)) }
        var files: [(name: String, text: String)] = []
        var missing: [String] = []
        for item in items {
            if let data = try? store.loadAttachment(id: item.id), let text = String(data: data, encoding: .utf8) {
                files.append((item.fileName, text))
            } else {
                missing.append(item.fileName)
            }
        }
        return (files, missing)
    }

    private static func validate(_ prompt: String, language: InterfaceLanguage) throws {
        guard prompt.count <= CLIRunOptions.promptLimit else {
            throw Problem(language, "材料、附件與成員提示合計超過 30,000 字，尚未送出。請縮短材料或減少附件。",
                          "Materials, attachments and instructions exceed 30,000 characters. Nothing was sent. Shorten the material or remove files.")
        }
    }
}
