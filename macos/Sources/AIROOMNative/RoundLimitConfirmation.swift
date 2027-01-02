import AIROOMCore
import AIROOMWording
import AppKit

@MainActor
final class RoundLimitConfirmation: NSObject {
    let alert = NSAlert()
    let table: RoundLimitTable
    let selectAllButton: NSButton
    let backup = NSTextView.scrollableTextView()
    private let count = NSTextField(labelWithString: "")
    private let primary, secondary: RoundLimitReview.Action?

    init(_ panel: RoundLimitPresentation.Panel, language: InterfaceLanguage) {
        if panel.conflicted == true {
            primary = panel.canUseRound == true ? .useRound : nil
            secondary = panel.secondary == nil ? nil : .useProposal
        } else {
            primary = panel.uncertain ? .keep : .reduce
            secondary = panel.uncertain ? .withdraw : nil
        }
        let allowsReduction = primary == .reduce
        table = RoundLimitTable(panel.choices, allowsReduction: allowsReduction)
        selectAllButton = NSButton(checkboxWithTitle: StudioI18n.t("全選", "Select All", language), target: nil, action: nil)
        super.init()
        alert.alertStyle = .warning
        alert.messageText = panel.title
        alert.informativeText = panel.message
        let cancel = alert.addButton(withTitle: panel.cancel)
        alert.addButton(withTitle: panel.primary).isEnabled = primary != nil && !allowsReduction
        if let secondary = panel.secondary { alert.addButton(withTitle: secondary) }
        // Start on Cancel and keep Escape available. A repeating Return
        // from the editor must never authorize a choice.
        alert.window.defaultButtonCell = nil
        cancel.keyEquivalent = "\u{1b}"

        // Leave room for the longer explanation and three version labels.
        let width: CGFloat = panel.conflicted == true ? 540 : 440
        let listHeight: CGFloat = panel.conflicted == true ? 142 : 214
        let list = RoundLimitScrollView(frame: NSRect(x: 0, y: 0, width: width, height: listHeight))
        list.hasVerticalScroller = true
        list.hasHorizontalScroller = true
        list.autohidesScrollers = true
        list.borderType = .bezelBorder
        list.documentView = table
        table.sizeToFitContent(minimumWidth: list.contentSize.width)

        let top = list.frame.maxY + (allowsReduction ? 32 : 6)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: width, height: top + 54))
        backup.frame = NSRect(x: 0, y: top, width: width, height: 54)
        backup.drawsBackground = false
        backup.autohidesScrollers = true
        if let location = backup.documentView as? NSTextView {
            location.isEditable = false
            location.isSelectable = true
            location.drawsBackground = false
            location.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            location.textContainer?.lineBreakMode = .byCharWrapping
            location.string = panel.backup
        }
        accessory.addSubview(backup)
        accessory.addSubview(list)
        if allowsReduction {
            selectAllButton.allowsMixedState = true
            selectAllButton.isEnabled = !panel.choices.isEmpty
            selectAllButton.target = self
            selectAllButton.action = #selector(toggleAll)
            selectAllButton.frame = NSRect(x: 0, y: list.frame.maxY + 5, width: 140, height: 22)
            count.frame = NSRect(x: 142, y: list.frame.maxY + 5, width: width - 142, height: 20)
            count.alignment = .right
            accessory.addSubview(selectAllButton)
            accessory.addSubview(count)
            table.onChecksChanged = { [weak self] in self?.refresh() }
            refresh()
        }
        alert.accessoryView = accessory
        // AppKit can centre the entire document if the table receives
        // initial focus. Open at the first row without authorizing a change.
        alert.window.initialFirstResponder = cancel
    }

    @objc private func toggleAll() {
        table.focusVisibleRows()
        table.checkAll(table.checkedRows.count != table.numberOfRows)
    }

    private func refresh() {
        let selected = table.checkedRows.count
        alert.buttons[1].isEnabled = selected > 0
        selectAllButton.state = selected == 0 ? .off : selected == table.numberOfRows ? .on : .mixed
        count.stringValue = "\(selected) / \(table.numberOfRows)"
    }

    func answer(_ response: NSApplication.ModalResponse) -> (RoundLimitReview.Action, [Int])? {
        if response == .alertThirdButtonReturn, let secondary { return (secondary, []) }
        guard response == .alertSecondButtonReturn, let primary else { return nil }
        if primary != .reduce { return (primary, []) }
        let selected = table.checkedRows
        return selected.isEmpty ? nil : (.reduce, Array(selected))
    }

    static func ask(_ review: RoundLimitReview, language: InterfaceLanguage) -> (RoundLimitReview.Action, [Int])? {
        let prompt = RoundLimitConfirmation(RoundLimitPresentation(language: language).panel(review), language: language)
        return prompt.answer(prompt.alert.runModal())
    }
}

/// AppKit otherwise centres a focused document, recycling the controls
/// under the pointer. A focus transfer must not change which row is there.
@MainActor
private final class RoundLimitScrollView: NSScrollView {
    private var focusing = false

    func focusTable() {
        focusing = true
        defer { focusing = false }
        window?.makeFirstResponder(documentView)
    }

    override func scroll(_ clipView: NSClipView, to point: NSPoint) {
        if !focusing { super.scroll(clipView, to: point) }
    }
}

/// AppKit's selection is the keyboard cursor. Only explicit checks authorize
/// a reduction, including when the rows scroll off screen and cells get reused.
@MainActor
final class RoundLimitTable: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    private(set) var checkedRows = IndexSet()
    var onChecksChanged: (() -> Void)?
    private let choices: [String]
    private let allowsReduction: Bool
    private let itemFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private let itemID = NSUserInterfaceItemIdentifier("round-file")

    init(_ choices: [String], allowsReduction: Bool) {
        self.choices = choices
        self.allowsReduction = allowsReduction
        super.init(frame: .zero)
        style = .plain
        headerView = nil
        rowHeight = 24
        intercellSpacing = .zero
        allowsEmptySelection = true
        allowsMultipleSelection = false
        columnAutoresizingStyle = .noColumnAutoresizing
        let column = NSTableColumn(identifier: itemID)
        column.resizingMask = []
        addTableColumn(column)
        dataSource = self
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    /// A single horizontally scrollable column keeps even long paths readable
    /// without calculating a different set of layout constraints for every file.
    func sizeToFitContent(minimumWidth: CGFloat) {
        let style: [NSAttributedString.Key: Any] = [.font: itemFont]
        let longest = choices.reduce(CGFloat(0)) { max($0, ($1 as NSString).size(withAttributes: style).width) }
        let width = max(minimumWidth, ceil(longest) + 44)
        tableColumns[0].maxWidth = width
        tableColumns[0].width = width
        reloadData()
    }

    func focusVisibleRows() {
        (enclosingScrollView as? RoundLimitScrollView)?.focusTable()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if allowsReduction, window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "a" {
            checkAll(true)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard allowsReduction, event.charactersIgnoringModifiers == " ",
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        if !event.isARepeat { toggleRow(selectedRow) }
    }

    override func mouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard allowsReduction, choices.indices.contains(index) else {
            super.mouseDown(with: event)
            return
        }
        // The checkbox receives its own clicks. Handle only clicks delivered
        // to the table here, without also forwarding them to the control.
        toggleRow(index, extending: event.modifierFlags.contains(.shift))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { choices.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { allowsReduction }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = makeView(withIdentifier: itemID, owner: self) as? RoundLimitCell
            ?? RoundLimitCell(font: itemFont, allowsReduction: allowsReduction)
        cell.identifier = itemID
        cell.textField?.stringValue = choices[row]
        cell.toolTip = choices[row]
        cell.box.setAccessibilityLabel(choices[row])
        cell.box.target = self
        cell.box.action = #selector(toggle(_:))
        cell.box.state = checkedRows.contains(row) ? .on : .off
        return cell
    }

    @objc private func toggle(_ sender: NSButton) {
        toggleRow(row(for: sender))
    }

    private func toggleRow(_ index: Int, extending: Bool = false) {
        guard allowsReduction, choices.indices.contains(index) else { return }
        let anchor = selectedRow
        focusVisibleRows()
        selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        if extending, choices.indices.contains(anchor) {
            checkedRows.insert(integersIn: min(anchor, index)...max(anchor, index))
        } else if checkedRows.contains(index) {
            checkedRows.remove(index)
        } else {
            checkedRows.insert(index)
        }
        refreshChecks()
    }

    func checkAll(_ checked: Bool) {
        guard allowsReduction else { return }
        checkedRows = checked ? IndexSet(integersIn: choices.indices) : IndexSet()
        refreshChecks()
    }

    private func refreshChecks() {
        enumerateAvailableRowViews { row, index in
            (row.view(atColumn: 0) as? RoundLimitCell)?.box.state = checkedRows.contains(index) ? .on : .off
        }
        onChecksChanged?()
    }
}

@MainActor
final class RoundLimitCell: NSTableCellView {
    let box = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    init(font: NSFont, allowsReduction: Bool) {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 24))
        if allowsReduction {
            box.frame = NSRect(x: 3, y: 2, width: 20, height: 20)
            addSubview(box)
        }
        let left: CGFloat = allowsReduction ? 28 : 5
        let label = NSTextField(labelWithString: "")
        label.font = font
        label.frame = NSRect(x: left, y: 2, width: bounds.width - left, height: 20)
        label.autoresizingMask = [.width]
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { nil }
}
