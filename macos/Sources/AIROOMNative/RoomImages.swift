import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AIROOMCore

/// Thumbnails of the pictures on a lounge entry; a click opens the viewer.
struct RoomImagesStrip: View {
    @ObservedObject var store: LoungeStore
    let images: [RoomImage]
    let onEdit: (RoomImage) -> Void
    @State private var viewing: RoomImage?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(images) { image in
                Button { viewing = image } label: {
                    RoomImageView(store: store, image: image).frame(maxWidth: images.count == 1 ? 320 : 160, maxHeight: images.count == 1 ? 320 : 160)
                }
                .buttonStyle(.studioPressable)
                .help(image.revisedPrompt ?? image.attachment.fileName)
            }
        }
        .sheet(item: $viewing) { image in
            RoomImageViewer(store: store, image: image, onEdit: { onEdit(image); viewing = nil })
        }
    }
}

/// Decrypts and shows one stored picture.
struct RoomImageView: View {
    @ObservedObject var store: LoungeStore
    let image: RoomImage
    var preview: Data?
    @State private var picture: NSImage?
    @State private var missing = false

    var body: some View {
        Group {
            if let picture {
                Image(nsImage: picture).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else if missing {
                Label(StudioI18n.t("圖片無法讀取", "Image unavailable", store.language), systemImage: "photo.badge.exclamationmark")
                    .font(.caption).foregroundStyle(.secondary).padding(10)
            } else {
                ProgressView().controlSize(.small).frame(width: 60, height: 60)
            }
        }
        .task(id: image.id) {
            picture = nil
            missing = false
            let data: Data?
            if let preview { data = preview }
            else { data = await store.imageGeneration.preview(image) }
            guard !Task.isCancelled else { return }
            if let data, let loaded = NSImage(data: data) { picture = loaded }
            else { missing = true }
        }
    }
}

private struct RoomImageViewer: View {
    @ObservedObject var store: LoungeStore
    @Environment(\.dismiss) private var dismiss
    let image: RoomImage
    let onEdit: () -> Void
    private enum Action { case save, copy }
    @State private var request: Action?
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoomImageView(store: store, image: image).frame(width: 680, height: 500)
            if let prompt = image.revisedPrompt, !prompt.isEmpty {
                // Long prompts wrap inside the sheet instead of widening it.
                ScrollView {
                    Text(t("Codex 實際使用的描述：", "Prompt Codex used: ") + prompt)
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 64)
            }
            HStack {
                Button { request = .save } label: { Label(t("另存新檔…", "Save As…"), systemImage: "square.and.arrow.down") }
                Button { request = .copy } label: { Label(t("拷貝", "Copy"), systemImage: "doc.on.doc") }
                Button { onEdit() } label: { Label(t("以這張修改", "Edit from this"), systemImage: "paintbrush") }
                    .disabled(!store.canGenerateImage)
                Spacer()
                Button(t("關閉", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 720)
        .task(id: request) {
            guard let request else { return }
            let data = await store.imageGeneration.preview(image)
            guard !Task.isCancelled else { return }
            self.request = nil
            guard let data else { return }
            switch request {
            case .save: save(data)
            case .copy: copy(data)
            }
        }
    }

    private func save(_ data: Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = image.attachment.fileName
        if let type = UTType(mimeType: image.attachment.mediaType) { panel.allowedContentTypes = [type] }
        if panel.runModal() == .OK, let url = panel.url { try? data.write(to: url, options: .atomic) }
    }

    private func copy(_ data: Data) {
        guard let picture = NSImage(data: data) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([picture])
    }
}

/// What to ask Codex to draw, with optional reference pictures.
struct ImageRequestSheet: View {
    @ObservedObject var store: LoungeStore
    @Environment(\.dismiss) private var dismiss
    let target: Int
    @State var text: String
    @State var references: [LoungeImageReference]
    private var canSubmit: Bool { target == store.draftGeneration && store.canGenerateImage }
    @State private var picking = false
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("請 Codex 畫圖", "Ask Codex for a picture")).font(.title3.weight(.semibold))
            Text(t("只打開 Codex 的圖片工具；不執行命令、不讀寫檔案、不上網搜尋。會用掉 Codex 的額度，失敗不會自動重送。",
                   "Only Codex's image tool is on: no commands, files or web search. Uses Codex quota; a failure is never re-sent."))
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .frame(minHeight: 110).font(.body).scrollContentBackground(.hidden).padding(8)
                .background(StudioWell(), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 8) {
                ForEach(references) { reference in
                    ZStack(alignment: .topTrailing) {
                        RoomImageView(store: store, image: reference.image, preview: reference.preview).frame(width: 72, height: 72)
                        Button { references.removeAll { $0.id == reference.id } } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                        }.buttonStyle(.plain)
                    }
                }
                Button { picking = true } label: { Label(t("加參考圖…", "Add reference…"), systemImage: "photo.badge.plus") }
                    .disabled(!canSubmit || references.count >= LoungeImageReference.limit)
                Spacer()
            }
            HStack {
                Spacer()
                Button(t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(t("請 Codex 畫", "Draw")) {
                    if store.generateImage(request: text, references: references, target: target) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 4_000 || !canSubmit)
            }
        }
        .padding(22)
        .frame(width: 560)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.png, .jpeg, .webP], allowsMultipleSelection: true) { result in
            guard canSubmit, case .success(let urls) = result else { return }
            for url in urls.prefix(max(0, LoungeImageReference.limit - references.count)) {
                if let image = store.imageGeneration.pickImageReference(url) { references.append(image) }
            }
        }
    }
}
