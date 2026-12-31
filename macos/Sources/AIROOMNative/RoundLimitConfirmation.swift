import AIROOMCore
import AIROOMWording
import AppKit

@MainActor
final class RoundLimitConfirmation: NSObject {
    let alert = NSAlert()
    private(set) var boxes: [NSButton] = []
    private let uncertain: Bool

    init(_ panel: RoundLimitPresentation.Panel) {
        uncertain = panel.uncertain
        super.init()
        alert.alertStyle = .warning
        alert.messageText = panel.title
        alert.informativeText = panel.message
        let cancel = alert.addButton(withTitle: panel.cancel)
        alert.addButton(withTitle: panel.primary).isEnabled = uncertain
        if let secondary = panel.secondary { alert.addButton(withTitle: secondary) }
        alert.window.defaultButtonCell = nil
        cancel.keyEquivalent = "\u{1b}"

        let width: CGFloat = 440
        let location = NSTextField(wrappingLabelWithString: panel.backup)
        location.isSelectable = true
        location.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        location.lineBreakMode = .byCharWrapping
        location.preferredMaxLayoutWidth = width - 20
        let rows = NSStackView(views: [location])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 8
        for item in panel.choices {
            let line = NSStackView()
            if !uncertain {
                let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(refresh))
                box.setAccessibilityLabel(item)
                boxes.append(box)
                line.addArrangedSubview(box)
            }
            let name = NSTextField(wrappingLabelWithString: item)
            name.lineBreakMode = .byCharWrapping
            name.preferredMaxLayoutWidth = width - 60
            name.isSelectable = true
            line.addArrangedSubview(name)
            rows.addArrangedSubview(line)
        }
        let list = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 214))
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder
        rows.translatesAutoresizingMaskIntoConstraints = false
        list.documentView = rows
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: list.contentView.topAnchor),
            rows.leadingAnchor.constraint(equalTo: list.contentView.leadingAnchor, constant: 6),
            rows.widthAnchor.constraint(equalToConstant: width - 26)
        ])
        alert.accessoryView = list
    }

    @objc func refresh() {
        alert.buttons[1].isEnabled = uncertain || boxes.contains { $0.state == .on }
    }

    func answer(_ response: NSApplication.ModalResponse) -> (RoundLimitReview.Action, [Int])? {
        if response == .alertThirdButtonReturn, uncertain { return (.withdraw, []) }
        guard response == .alertSecondButtonReturn else { return nil }
        if uncertain { return (.keep, []) }
        let selected = boxes.indices.filter { boxes[$0].state == .on }
        return selected.isEmpty ? nil : (.reduce, selected)
    }

    static func ask(_ review: RoundLimitReview, language: InterfaceLanguage) -> (RoundLimitReview.Action, [Int])? {
        let prompt = RoundLimitConfirmation(RoundLimitPresentation(language: language).panel(review))
        return prompt.answer(prompt.alert.runModal())
    }
}
