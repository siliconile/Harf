import AppKit

@MainActor
final class TerminalColorEditor: NSObject {
    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 390),
        styleMask: [.titled], backing: .buffered, defer: false
    )
    private let presets = NSPopUpButton(frame: .zero, pullsDown: false)
    private let preview = NSTextField(wrappingLabelWithString: "")
    private var wells: [NSColorWell] = []
    private var settings: TerminalColorSettings

    private static let fields: [(String, WritableKeyPath<TerminalColorScheme, TerminalRGB>)] = [
        ("Text", \.foreground), ("Background", \.background),
        ("Cursor", \.cursor), ("Cursor Text", \.cursorText),
        ("Selection", \.selection), ("Selected Text", \.selectionText)
    ]
    private static let ansiLabels = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"]

    init(settings: TerminalColorSettings) {
        self.settings = settings
        super.init()
        panel.title = "Color Schemes"
        panel.isReleasedWhenClosed = false
        build()
        refresh()
    }

    func present(from window: NSWindow, apply: @escaping (TerminalColorSettings) -> Void) {
        window.beginSheet(panel) { [self] response in
            if response == .OK { apply(settings) }
        }
    }

    private func build() {
        let root = NSView()
        panel.contentView = root
        let pickerLabel = NSTextField(labelWithString: "Scheme")
        pickerLabel.font = .systemFont(ofSize: 13, weight: .medium)
        presets.addItems(withTitles: TerminalColorSettings.Choice.allCases.map(\.title))
        presets.target = self
        presets.action = #selector(selectPreset)
        presets.menu?.autoenablesItems = false
        presets.setAccessibilityLabel("Color Scheme")
        let picker = NSStackView(views: [pickerLabel, presets])
        picker.alignment = .centerY
        picker.spacing = 12

        let previewArea = NSView()
        previewArea.wantsLayer = true
        previewArea.layer?.cornerRadius = 8
        previewArea.layer?.borderWidth = 1
        previewArea.layer?.borderColor = NSColor.separatorColor.cgColor
        preview.setAccessibilityLabel("Terminal color preview")
        preview.translatesAutoresizingMaskIntoConstraints = false
        previewArea.addSubview(preview)
        NSLayoutConstraint.activate([
            previewArea.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
            preview.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor, constant: 14),
            preview.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor, constant: -14),
            preview.centerYAnchor.constraint(equalTo: previewArea.centerYAnchor)
        ])

        var mainRows: [[NSView]] = []
        for index in stride(from: 0, to: Self.fields.count, by: 2) {
            let first = Self.fields[index].0
            let second = Self.fields[index + 1].0
            mainRows.append([
                NSTextField(labelWithString: first), makeWell(first),
                NSTextField(labelWithString: second), makeWell(second)
            ])
        }
        let main = NSGridView(views: mainRows)
        main.rowSpacing = 6
        main.columnSpacing = 16
        main.yPlacement = .center
        main.column(at: 2).leadingPadding = 24

        var ansiRows: [[NSView]] = [[NSView()] + Self.ansiLabels.map { title in
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 10)
            label.alignment = .center
            label.textColor = .secondaryLabelColor
            return label
        }]
        for mode in ["Normal", "Bright"] {
            ansiRows.append([NSTextField(labelWithString: mode)] + Self.ansiLabels.map {
                makeWell("\(mode) \($0)")
            })
        }
        let ansi = NSGridView(views: ansiRows)
        ansi.columnSpacing = 8
        ansi.rowSpacing = 4
        ansi.yPlacement = .center

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelChanges))
        cancel.keyEquivalent = "\u{001B}"
        let apply = NSButton(title: "Apply", target: self, action: #selector(applyChanges))
        apply.keyEquivalent = "\r"
        let actions = NSStackView(views: [cancel, apply])
        actions.spacing = 8
        actions.alignment = .centerY

        for view in [picker, previewArea, main, ansi, actions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            picker.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            previewArea.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 14),
            previewArea.leadingAnchor.constraint(equalTo: picker.leadingAnchor),
            previewArea.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            main.topAnchor.constraint(equalTo: previewArea.bottomAnchor, constant: 15),
            main.leadingAnchor.constraint(equalTo: picker.leadingAnchor),
            ansi.topAnchor.constraint(equalTo: main.bottomAnchor, constant: 13),
            ansi.leadingAnchor.constraint(equalTo: picker.leadingAnchor),
            ansi.trailingAnchor.constraint(lessThanOrEqualTo: previewArea.trailingAnchor),
            actions.topAnchor.constraint(greaterThanOrEqualTo: ansi.bottomAnchor, constant: 10),
            actions.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            actions.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor)
        ])
    }

    private func makeWell(_ label: String) -> NSColorWell {
        let well = NSColorWell()
        well.colorWellStyle = .minimal
        well.supportsAlpha = false
        well.setAccessibilityLabel(label)
        well.tag = wells.count
        well.target = self
        well.action = #selector(changeColor(_:))
        well.translatesAutoresizingMaskIntoConstraints = false
        well.widthAnchor.constraint(equalToConstant: 30).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        wells.append(well)
        return well
    }

    private func refresh() {
        if let index = TerminalColorSettings.Choice.allCases.firstIndex(of: settings.choice) {
            presets.selectItem(at: index)
        }
        presets.item(withTitle: TerminalColorSettings.Choice.custom.title)?.isEnabled = settings.custom != nil
        let scheme = settings.scheme
        let colors = Self.fields.map { scheme[keyPath: $0.1] } + scheme.ansi
        for (well, color) in zip(wells, colors) {
            well.color = color.nativeColor
            well.toolTip = color.hex
        }
        updatePreview(scheme)
    }

    private func updatePreview(_ scheme: TerminalColorScheme) {
        preview.superview?.layer?.backgroundColor = scheme.background.nativeColor.cgColor
        let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        let text = NSMutableAttributedString()
        func append(_ value: String, color: TerminalRGB, background: TerminalRGB? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color.nativeColor]
            if let background { attributes[.backgroundColor] = background.nativeColor }
            text.append(NSAttributedString(string: value, attributes: attributes))
        }
        append("% ", color: scheme.ansi[2])
        append("printf ", color: scheme.foreground)
        append("'مرحبًا يا Harf'\n", color: scheme.ansi[3])
        append(" selected text ", color: scheme.selectionText, background: scheme.selection)
        append("  ", color: scheme.foreground)
        append("H", color: scheme.cursorText, background: scheme.cursor)
        preview.attributedStringValue = text
    }

    @objc private func selectPreset() {
        let index = presets.indexOfSelectedItem
        guard TerminalColorSettings.Choice.allCases.indices.contains(index) else { return }
        settings.choice = TerminalColorSettings.Choice.allCases[index]
        refresh()
    }

    @objc private func changeColor(_ well: NSColorWell) {
        guard wells.indices.contains(well.tag), let color = TerminalRGB(nativeColor: well.color) else { return }
        var scheme = settings.scheme
        if well.tag < Self.fields.count {
            scheme[keyPath: Self.fields[well.tag].1] = color
        } else {
            scheme.ansi[well.tag - Self.fields.count] = color
        }
        settings.custom = scheme
        settings.choice = .custom
        well.toolTip = color.hex
        presets.item(withTitle: TerminalColorSettings.Choice.custom.title)?.isEnabled = true
        presets.selectItem(withTitle: TerminalColorSettings.Choice.custom.title)
        updatePreview(scheme)
    }

    @objc private func cancelChanges() { finish(.cancel) }
    @objc private func applyChanges() { finish(.OK) }

    private func finish(_ response: NSApplication.ModalResponse) {
        for well in wells where well.isActive { well.deactivate() }
        panel.sheetParent?.endSheet(panel, returnCode: response)
        panel.orderOut(nil)
    }
}
