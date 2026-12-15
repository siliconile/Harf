import AppKit

@MainActor
final class CommandPalette: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private struct Entry {
        let item: NSMenuItem
        let shortcut: String
        let keywords: String
    }

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 510, height: 360),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let search = NSSearchField()
    private let table = NSTableView()
    private let execute = NSButton()
    private let empty = NSTextField(labelWithString: "No matching commands")
    private let entries: [Entry]
    private var matches: [Entry] = []
    private var chosen: NSMenuItem?

    init(items: [NSMenuItem]) {
        let aliases = ["configuration": "ملف إعدادات toml", "reload": "إعادة تحميل", "quick": "سريع سريعة طرفية", "settings": "إعدادات ضبط", "keyboard": "اختصارات لوحة المفاتيح",
                       "color": "ألوان ثيم", "workspace": "مساحة عمل مشروع", "open": "فتح",
                       "save": "حفظ", "tab": "تاب تبويب", "window": "نافذة", "new": "جديد",
                       "rename": "تسمية", "close": "إغلاق", "split": "تقسيم", "pane": "جزء",
                       "right": "يمين", "below": "أسفل تحت", "history": "سجل الأوامر",
                       "find": "بحث", "zoom": "تكبير", "copy": "نسخ", "update": "تحديث",
                       "notification": "إشعارات", "restore": "استعادة", "delete": "حذف"]
        entries = items.map { item in
            let shortcut = item.keyEquivalent.isEmpty ? "" : KeyBinding(item.keyEquivalent, item.keyEquivalentModifierMask).label
            let title = item.title.lowercased()
            let arabic = aliases.compactMap { title.contains($0.key) ? $0.value : nil }.joined(separator: " ")
            return Entry(item: item, shortcut: shortcut, keywords: title + " " + shortcut + " " + arabic)
        }
        super.init()
    }

    func present(in window: NSWindow) {
        guard let content = panel.contentView else { return }
        panel.title = "Command Palette"
        search.placeholderString = "Search Harf commands and workspaces"
        search.delegate = self
        search.controlSize = .large
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 29
        let command = NSTableColumn(identifier: .init("Action"))
        let keys = NSTableColumn(identifier: .init("Shortcut"))
        keys.width = 108
        keys.resizingMask = []
        table.addTableColumn(command)
        table.addTableColumn(keys)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(run)
        empty.textColor = .secondaryLabelColor
        let hint = NSTextField(labelWithString: "↑ ↓  Select     ↩  Run     Esc  Cancel")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(dismiss))
        cancel.keyEquivalent = "\u{1b}"
        execute.title = "Run"
        execute.bezelStyle = .rounded
        execute.target = self
        execute.action = #selector(run)
        execute.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancel, execute])
        for view in [search, scroll, empty, hint, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -10),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            hint.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            hint.centerYAnchor.constraint(equalTo: buttons.centerYAnchor),
            buttons.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
        content.layoutSubtreeIfNeeded()
        command.width = max(120, scroll.contentSize.width - keys.width - 2 * table.intercellSpacing.width - 4)
        filter()
        panel.initialFirstResponder = search
        window.beginSheet(panel) { [self] _ in
            guard let item = chosen else { return }
            // AppKit may still report the outgoing sheet during its completion handler.
            DispatchQueue.main.async {
                guard window.isVisible, window.attachedSheet == nil,
                      let target = item.target, let action = item.action else { return }
                if let controller = target as? HarfWindowController {
                    guard controller.window === window, controller.validateMenuItem(item) else { return }
                }
                NSApp.sendAction(action, to: target, from: item)
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    private func filter() {
        let terms = search.stringValue.split(whereSeparator: \.isWhitespace).map(String.init)
        matches = entries.filter { entry in terms.allSatisfy { entry.keywords.localizedStandardContains($0) } }
        table.reloadData()
        empty.isHidden = !matches.isEmpty
        execute.isEnabled = !matches.isEmpty
        select(0)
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
        case #selector(NSResponder.insertNewline(_:)): run()
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let id = column?.identifier, matches.indices.contains(row) else { return nil }
        let label = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        label.identifier = id
        let entry = matches[row]
        let command = id.rawValue == "Action"
        label.stringValue = command ? (entry.item.state == .on ? "✓  " : "") + entry.item.title : entry.shortcut
        label.alignment = command ? .natural : .right
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = label.stringValue
        return label
    }

    @objc private func dismiss() { panel.sheetParent?.endSheet(panel) }

    @objc private func run() {
        guard matches.indices.contains(table.selectedRow) else { return }
        chosen = matches[table.selectedRow].item
        dismiss()
    }
}
