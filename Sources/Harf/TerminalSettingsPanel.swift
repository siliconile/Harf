import AppKit
import SwiftTerm

@MainActor
final class TerminalSettingsPanel: NSPanel {
    enum Section: String, CaseIterable {
        case general = "General", appearance = "Appearance", terminal = "Terminal", shortcuts = "Shortcuts"
    }

    struct Values {
        var fonts: TerminalFonts
        var preferences: TerminalPreferences
        var restoreSession: Bool
        var notifications: Bool
        var updates: Bool
        var shortcuts: KeyboardShortcuts
        var quickShortcut: QuickShortcut = .space
        var configuration = HarfConfiguration()
    }

    private let notifications = NSButton(checkboxWithTitle: "Background Notifications", target: nil, action: nil)
    private let updates = NSButton(checkboxWithTitle: "Automatically Check for Updates", target: nil, action: nil)
    private let quick = NSPopUpButton()
    private let editor = ShortcutEditor()
    private var pages: [Section: NSView] = [:]
    private let container = NSView()
    private let initial: Values
    private let sections = NSSegmentedControl(labels: Section.allCases.map(\.rawValue),
                                              trackingMode: .selectOne, target: nil, action: nil)
    private let primary = NSPopUpButton()
    private let arabic = NSPopUpButton()
    private let size = NSPopUpButton()
    private let height = NSPopUpButton()
    private let cursor = NSPopUpButton()
    private let scrollback = NSPopUpButton()
    private let opacity = NSPopUpButton()
    private let blur = NSButton(checkboxWithTitle: "Blur behind window", target: nil, action: nil)
    private let renderer = NSPopUpButton()
    private let configHint = NSTextField(labelWithString: "Some values come from harf.toml")
    private let historyHint = NSTextField(labelWithString: "")
    private var originalLimit = 0
    private let restore = NSButton(checkboxWithTitle: "Restore Session on Launch", target: nil, action: nil)
    private lazy var preview = TerminalView(frame: NSRect(x: 0, y: 0, width: 450, height: 108),
                                       options: TerminalOptions(scrollback: 0))

    init(values: Values) {
        initial = values
        super.init(contentRect: NSRect(x: 0, y: 0, width: 500, height: 460),
                   styleMask: [.titled], backing: .buffered, defer: false)
        title = "Settings"
        isReleasedWhenClosed = false
        restore.state = values.restoreSession ? .on : .off
        notifications.state = values.notifications ? .on : .off
        updates.state = values.updates ? .on : .off
        sections.target = self
        sections.action = #selector(changeSection)
        sections.setAccessibilityLabel("Settings section")
        sections.segmentDistribution = .fillEqually
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelChanges))
        let save = NSButton(title: "Apply", target: self, action: #selector(saveChanges))
        cancel.keyEquivalent = "\u{1b}"
        save.keyEquivalent = "\r"
        configHint.font = .systemFont(ofSize: 11)
        configHint.textColor = .secondaryLabelColor
        configHint.isHidden = true
        let actions = NSStackView(views: [configHint, NSView(), cancel, save])
        let divider = NSBox()
        divider.boxType = .separator
        let root = NSView()
        contentView = root
        for view in [sections, container, divider, actions] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
            view.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24).isActive = true
            view.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24).isActive = true
        }
        NSLayoutConstraint.activate([
            sections.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            container.topAnchor.constraint(equalTo: sections.bottomAnchor, constant: 18),
            container.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -12),
            divider.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -12),
            actions.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(values:)") }

    var onDismiss: (() -> Void)?

    func present(from window: NSWindow, section: Section, apply: @escaping (Values) -> Void) {
        sections.selectedSegment = Section.allCases.firstIndex(of: section)!
        changeSection()
        window.beginSheet(self) { [self] response in
            defer { onDismiss?() }
            guard response == .OK else { return }
            var result = initial
            result.restoreSession = restore.state == .on
            result.notifications = notifications.state == .on
            result.updates = updates.state == .on
            if pages[.general] != nil { result.quickShortcut = QuickShortcut.allCases[quick.indexOfSelectedItem] }
            if pages[.appearance] != nil {
                result.fonts = selection
                result.preferences.opacity = TerminalPreferences.opacities[opacity.indexOfSelectedItem]
                result.preferences.blur = blur.state == .on
            }
            if pages[.terminal] != nil {
                result.preferences.cursor = CursorStyle.allCases[cursor.indexOfSelectedItem]
                result.preferences.scrollback = TerminalPreferences.limits[scrollback.indexOfSelectedItem]
                result.preferences.metal = renderer.indexOfSelectedItem == 1
            }
            if pages[.shortcuts] != nil { result.shortcuts = editor.draft }
            apply(result)
        }
    }

    @objc private func changeSection() {
        editor.stopRecording()
        let section = Section.allCases[sections.selectedSegment]
        container.subviews.forEach { $0.removeFromSuperview() }
        let firstVisit = pages[section] == nil
        let page = pages[section] ?? makePage(section)
        pages[section] = page
        let fields: [(NSControl, String)]
        switch section {
        case .appearance:
            fields = [(primary, "font.family"), (arabic, "font.arabic_family"), (size, "font.size"),
                      (height, "font.line_height"), (opacity, "window.opacity"), (blur, "window.blur")]
        case .terminal:
            fields = [(cursor, "terminal.cursor"), (scrollback, "terminal.scrollback"), (renderer, "terminal.renderer")]
        default: fields = []
        }
        let managed = fields.filter { initial.configuration.keys.contains($0.1) }
        configHint.isHidden = managed.isEmpty
        for (control, key) in managed {
            control.isEnabled = false
            control.toolTip = "Set by \(key) in harf.toml"
        }
        page.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: container.topAnchor),
            page.centerXAnchor.constraint(equalTo: container.centerXAnchor)
        ])
        contentView?.layoutSubtreeIfNeeded()
        if firstVisit && section == .shortcuts { editor.scrollToStart() }
        if firstVisit && section == .appearance { select(initial.fonts) }
        recalculateKeyViewLoop()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        editor.capture(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if !editor.capture(event) { super.sendEvent(event) }
    }

    private func note(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        return field
    }

    private func makePage(_ section: Section) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        switch section {
        case .general:
            for (button, detail) in [
                (restore, "Reopen tabs and split panes with fresh shells in their last folders."),
                (notifications, "Get alerts for background bells and long-running commands."),
                (updates, "Check GitHub Releases on launch and once a day.")
            ] {
                stack.addArrangedSubview(button)
                let description = note(detail)
                stack.addArrangedSubview(description)
                stack.setCustomSpacing(24, after: description)
            }
            quick.addItems(withTitles: QuickShortcut.allCases.map(\.label))
            quick.selectItem(at: QuickShortcut.allCases.firstIndex(of: initial.quickShortcut)!)
            stack.addArrangedSubview(grid([("Quick Terminal shortcut", quick)]))
            stack.addArrangedSubview(note("Show or hide Quick Terminal from any app while Harf is running."))
        case .appearance: configureAppearance(stack)
        case .terminal: configureTerminal(stack)
        case .shortcuts: return editor.makeView(shortcuts: initial.shortcuts)
        }
        stack.widthAnchor.constraint(equalToConstant: 436).isActive = true
        return stack
    }

    private func grid(_ fields: [(String, NSPopUpButton)]) -> NSGridView {
        let grid = NSGridView(views: fields.map { label, picker -> [NSView] in
            picker.setAccessibilityLabel(label)
            return [NSTextField(labelWithString: label), picker]
        })
        grid.rowSpacing = 6
        grid.columnSpacing = 18
        grid.yPlacement = .center
        grid.column(at: 0).width = 148
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill
        grid.widthAnchor.constraint(equalToConstant: 436).isActive = true
        return grid
    }

    private func configureTerminal(_ stack: NSStackView) {
        let preferences = initial.preferences
        cursor.addItems(withTitles: CursorStyle.allCases.map(\.displayName))
        cursor.selectItem(withTitle: preferences.cursor.displayName)
        originalLimit = preferences.scrollback
        scrollback.addItems(withTitles: TerminalPreferences.limits.map { $0 == 0 ? "Off" : "\($0.formatted()) lines" })
        scrollback.selectItem(at: TerminalPreferences.limits.firstIndex(of: originalLimit) ?? 3)
        scrollback.target = self
        scrollback.action = #selector(updateHistoryHint)
        historyHint.font = .systemFont(ofSize: 11)
        updateHistoryHint()
        renderer.addItems(withTitles: ["Core Graphics", "Metal (Experimental)"])
        renderer.selectItem(at: preferences.metal ? 1 : 0)
        stack.addArrangedSubview(grid([("Cursor", cursor), ("Scrollback", scrollback), ("Renderer", renderer)]))
        stack.addArrangedSubview(historyHint)
    }

    private func configureAppearance(_ stack: NSStackView) {
        let preferences = initial.preferences
        primary.addItem(withTitle: "System Monospaced")
        arabic.addItem(withTitle: "Automatic")
        let manager = NSFontManager.shared
        for family in manager.availableFontFamilies.sorted() {
            guard let face = manager.font(withFamily: family, traits: [], weight: 5, size: 14) else { continue }
            if face.isFixedPitch {
                primary.addItem(withTitle: family)
                primary.lastItem?.representedObject = face.fontName
            }
            if TerminalFonts.supportsArabic(face) {
                arabic.addItem(withTitle: family)
                arabic.lastItem?.representedObject = face.fontName
            }
        }
        size.addItems(withTitles: TerminalFonts.sizes.map { "\($0) pt" })
        height.addItems(withTitles: TerminalFonts.heights.map { "\($0)%" })
        for picker in [primary, arabic, size, height] {
            picker.target = self
            picker.action = #selector(updatePreview)
        }
        let grid = grid([("Programming font", primary), ("Arabic fallback", arabic),
                         ("Font size", size), ("Line height", height)])
        opacity.addItems(withTitles: TerminalPreferences.opacities.map { "\($0)%" })
        opacity.selectItem(withTitle: "\(preferences.opacity)%")
        opacity.setAccessibilityLabel("Background opacity")
        opacity.target = self
        opacity.action = #selector(updateBlur)
        blur.state = preferences.blur ? .on : .off
        blur.toolTip = "Requires opacity below 100% and Reduce Transparency turned off in macOS."
        updateBlur()
        let background = NSStackView(views: [opacity, blur])
        background.alignment = .centerY
        grid.addRow(with: [NSTextField(labelWithString: "Background opacity"), background])
        stack.addArrangedSubview(grid)
        stack.addArrangedSubview(note("The Arabic font supplies characters missing from the programming font."))
        HarfPalette.scheme.apply(to: preview)
        preview.setAccessibilityLabel("Font preview")
        stack.addArrangedSubview(preview)
        preview.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 96).isActive = true
        stack.addArrangedSubview(NSButton(title: "Reset Fonts", target: self, action: #selector(resetFonts)))
    }

    @objc private func updateBlur() {
        blur.isEnabled = opacity.indexOfSelectedItem > 0 && !initial.configuration.keys.contains("window.blur")
    }

    @objc private func updateHistoryHint() {
        let reducing = TerminalPreferences.limits[scrollback.indexOfSelectedItem] < originalLimit
        historyHint.stringValue = reducing
            ? "Applying a lower limit discards older lines in open panes."
            : "Higher scrollback limits can use more memory per pane."
        historyHint.textColor = reducing ? .systemOrange : .secondaryLabelColor
    }

    private var selection: TerminalFonts {
        TerminalFonts(primary: primary.selectedItem?.representedObject as? String,
                      arabic: arabic.selectedItem?.representedObject as? String,
                      size: size.indexOfSelectedItem + TerminalFonts.sizes.lowerBound,
                      height: TerminalFonts.heights[height.indexOfSelectedItem])
    }

    private func select(_ fonts: TerminalFonts) {
        for (button, name) in [(primary, fonts.primary), (arabic, fonts.arabic)] {
            button.selectItem(at: button.itemArray.firstIndex { ($0.representedObject as? String) == name } ?? 0)
        }
        size.selectItem(withTitle: "\(fonts.size) pt")
        height.selectItem(withTitle: "\(fonts.height)%")
        updatePreview()
    }

    @objc private func updatePreview() {
        selection.apply(to: preview)
        preview.feed(text: "\u{1b}[2J\u{1b}[H\u{1b}[?25l$ echo 'مرحبا Harf'\r\n~/project  0123456789")
    }

    @objc private func resetFonts() { select(initial.configuration.fonts(over: TerminalFonts())) }
    @objc private func cancelChanges() { sheetParent?.endSheet(self, returnCode: .cancel) }
    @objc private func saveChanges() { sheetParent?.endSheet(self, returnCode: .OK) }
}
