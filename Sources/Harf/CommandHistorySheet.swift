import AppKit

@MainActor
final class CommandHistorySheet: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private weak var pane: HarfTerminalView?
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 356),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let search = NSSearchField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "")
    private let insert = NSButton()
    private let copyButton = NSButton()
    private let clear = NSButton()
    private var records: [CommandRecord]
    private var matches: [CommandRecord] = []

    init(pane: HarfTerminalView) {
        self.pane = pane
        records = pane.monitor.history
        super.init()
    }

    func present(in window: NSWindow) {
        guard let content = panel.contentView else { return }
        panel.title = "Command History"
        search.placeholderString = "Search commands in this pane"
        search.delegate = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        table.style = .plain
        table.headerView = nil
        table.rowHeight = 25
        table.usesAlternatingRowBackgroundColors = true
        let line = NSTableColumn(identifier: .init("Command"))
        line.width = 320
        let status = NSTableColumn(identifier: .init("Result"))
        status.width = 144
        status.resizingMask = []
        table.addTableColumn(line)
        table.addTableColumn(status)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(insertCommand)
        scroll.documentView = table
        empty.textColor = .secondaryLabelColor
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(dismiss))
        cancel.keyEquivalent = "\u{1b}"
        for (button, title, action) in [(clear, "Clear History", #selector(clearHistory)),
                                        (copyButton, "Copy", #selector(copyCommand)),
                                        (insert, "Insert", #selector(insertCommand))] {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        insert.keyEquivalent = "\r"
        insert.toolTip = "Paste at the shell cursor without pressing Return"
        let buttons = NSStackView(views: [cancel, copyButton, insert])
        for view in [search, scroll, empty, clear, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let margin = content.layoutMarginsGuide
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            search.leadingAnchor.constraint(equalTo: margin.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: margin.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            buttons.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            clear.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            clear.centerYAnchor.constraint(equalTo: buttons.centerYAnchor)
        ])
        content.layoutSubtreeIfNeeded()
        line.width = max(120, scroll.contentSize.width - status.width - table.intercellSpacing.width * 2 - 4)
        filter()
        panel.initialFirstResponder = search
        window.beginSheet(panel) { [self] _ in
            if let pane, pane.window === window { window.makeFirstResponder(pane) }
        }
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    private func filter() {
        let query = search.stringValue
        matches = query.isEmpty ? records : records.filter { $0.text.localizedCaseInsensitiveContains(query) }
        table.reloadData()
        empty.stringValue = records.isEmpty ? "No completed commands in this pane" : "No matching commands"
        empty.isHidden = !matches.isEmpty
        clear.isEnabled = !records.isEmpty
        if !matches.isEmpty { select(0) }
        updateActions()
    }

    private func select(_ row: Int) {
        guard matches.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1)
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1)
        case #selector(NSResponder.insertNewline(_:)): insertCommand()
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let id = column?.identifier else { return nil }
        let label = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField
            ?? NSTextField(labelWithString: "")
        label.identifier = id
        let command = id.rawValue == "Command"
        label.stringValue = command ? matches[row].text : matches[row].result.summary ?? ""
        label.font = command ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
        label.alignment = command ? .left : .right
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = label.stringValue
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateActions() }

    private func updateActions() {
        copyButton.isEnabled = matches.indices.contains(table.selectedRow)
        insert.isEnabled = copyButton.isEnabled && pane?.canInsertHistory == true
    }

    @objc private func clearHistory() {
        pane?.monitor.clearHistory()
        records = []
        search.stringValue = ""
        filter()
    }

    @objc private func dismiss() { panel.sheetParent?.endSheet(panel) }

    @objc private func copyCommand() {
        guard matches.indices.contains(table.selectedRow) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(matches[table.selectedRow].text, forType: .string)
        dismiss()
    }

    @objc private func insertCommand() {
        guard matches.indices.contains(table.selectedRow), let pane,
              pane.window === panel.sheetParent, pane.canInsertHistory else { NSSound.beep(); return }
        pane.pasteText(matches[table.selectedRow].text)
        dismiss()
    }
}
