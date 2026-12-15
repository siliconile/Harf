import AppKit

@MainActor
enum HarfPalette {
    private(set) static var scheme = TerminalColorScheme.apprentice

    static var canvas: NSColor { scheme.background.nativeColor }
    static var chrome: NSColor { scheme.background.nativeColor }
    static var raised: NSColor { scheme.background.nativeColor.blended(withFraction: 0.10, of: scheme.foreground.nativeColor) ?? scheme.background.nativeColor }
    static var stroke: NSColor { scheme.background.nativeColor.blended(withFraction: 0.18, of: scheme.foreground.nativeColor) ?? scheme.background.nativeColor }
    private(set) static var text = TerminalColorScheme.apprentice.foreground.nativeColor
    private(set) static var muted = text
    private(set) static var accent = TerminalColorScheme.apprentice.ansi[12].nativeColor

    static func apply(_ scheme: TerminalColorScheme) {
        self.scheme = scheme
        // Keep controls readable even when a custom terminal palette has low contrast.
        let background = luminance(chrome)
        let fallback: NSColor = background > 0.179 ? .black : .white
        func readable(_ color: NSColor, on surface: NSColor, fallback: NSColor) -> NSColor {
            let a = luminance(color), b = luminance(surface)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05) >= 4.5 ? color : fallback
        }
        text = readable(scheme.foreground.nativeColor, on: chrome, fallback: fallback)
        muted = readable(chrome.blended(withFraction: 0.72, of: text) ?? text, on: chrome, fallback: text)
        accent = readable(scheme.ansi[12].nativeColor, on: raised,
                          fallback: luminance(raised) > 0.179 ? .black : .white)
    }

    private static func luminance(_ color: NSColor) -> CGFloat {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
}

@MainActor
func chromeButton(_ symbol: String, label: String,
                  target: AnyObject, action: Selector) -> NSButton {
    let button = NSButton(title: "", target: target, action: action)
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
    button.imagePosition = .imageOnly
    button.isBordered = false
    button.focusRingType = .exterior
    button.contentTintColor = HarfPalette.text
    button.toolTip = label
    button.setAccessibilityLabel(label)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.heightAnchor.constraint(equalToConstant: 28).isActive = true
    button.widthAnchor.constraint(equalToConstant: 30).isActive = true
    return button
}

@MainActor
final class HarfWindow: NSWindow {
    weak var tabStrip: HarfTabStrip?
    var shortcuts = KeyboardShortcuts()
    var onSplitShortcut: ((Bool) -> Bool)?
    var onZoomShortcut: (() -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        // The full-size content view extends behind the native title bar.
        // Deliver strip clicks before AppKit can treat them as title-bar drags.
        if (event.type == .leftMouseDown || event.type == .leftMouseUp || event.type == .leftMouseDragged || event.type == .keyDown),
           tabStrip?.handleMouseEvent(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.contains(.command), attachedSheet == nil {
            let binding = KeyBinding(event: event)
            if binding == shortcuts[.zoomPane], onZoomShortcut?() == true { return true }
            if binding == shortcuts[.splitRight], onSplitShortcut?(true) == true { return true }
            if binding == shortcuts[.splitBelow], onSplitShortcut?(false) == true { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class HarfTabStrip: NSView {
    static let windowControlsWidth: CGFloat = 82
    var onNewTab: (() -> Void)?
    weak var tabScroll: NSScrollView?
    var titleButtons: [NSButton] = []

    var onTabDrag: ((Int, NSPoint, Bool) -> Void)?
    var onCancelDrag: (() -> Void)?
    private weak var pressedButton: NSButton?
    private var candidate: (number: Int, origin: NSPoint)?
    private var dragging = false

    func cancelDrag() {
        pressedButton?.highlight(false)
        pressedButton = nil
        candidate = nil
        if dragging { onCancelDrag?() }
        dragging = false
    }

    override func layout() {
        super.layout()
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type),
                  let parent = button.superview else { continue }
            let y = convert(center, to: parent).y - button.frame.height / 2
            if button.frame.minY != y {
                button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y))
            }
        }
    }

    func handleMouseEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown:
            guard candidate != nil, event.keyCode == 53 else { return false }
            cancelDrag()
            return true
        case .leftMouseDown:
            cancelDrag()
            guard let window, let hit = hitView(at: event.locationInWindow) else { return false }
            if hit is NSScroller { return false }
            let stack = tabScroll?.documentView as? NSStackView
            if let button = hit as? NSButton {
                if button.isEnabled, stack?.arrangedSubviews.contains(where: {
                    ($0 as? HarfTabChip)?.selectButton === button
                }) == true {
                    candidate = (button.tag, event.locationInWindow)
                }
                if button.isEnabled {
                    pressedButton = button
                    button.highlight(true)
                }
            } else if event.clickCount == 2 {
                onNewTab?()
            } else if event.clickCount == 1 {
                if event.modifierFlags.contains(.option), stack?.arrangedSubviews.count == 1,
                   let chip = stack?.arrangedSubviews.first as? HarfTabChip {
                    candidate = (chip.selectButton.tag, event.locationInWindow)
                } else {
                    window.performDrag(with: event)
                }
            }
            return true
        case .leftMouseDragged:
            guard let candidate, let window else { return false }
            let point = event.locationInWindow
            if !dragging {
                guard hypot(point.x - candidate.origin.x, point.y - candidate.origin.y) >= 5 else { return true }
                dragging = true
                pressedButton?.highlight(false)
            }
            onTabDrag?(candidate.number, window.convertPoint(toScreen: point), false)
            return true
        case .leftMouseUp:
            if let candidate, dragging, let window {
                cancelDrag()
                onTabDrag?(candidate.number, window.convertPoint(toScreen: event.locationInWindow), true)
                return true
            }
            candidate = nil
            guard let button = pressedButton else { return false }
            pressedButton = nil
            button.highlight(false)
            if hitView(at: event.locationInWindow) === button {
                button.performClick(nil)
            }
            return true
        default:
            return false
        }
    }

    private func hitView(at location: NSPoint) -> NSView? {
        let point = convert(location, from: nil)
        guard bounds.contains(point), point.x >= Self.windowControlsWidth else { return nil }

        func contains(_ view: NSView) -> Bool {
            !view.isHiddenOrHasHiddenAncestor && view.bounds.contains(view.convert(location, from: nil))
        }
        if let button = titleButtons.first(where: contains) { return button }
        if let scroll = tabScroll, contains(scroll) {
            if let scroller = scroll.horizontalScroller, scroller.alphaValue > 0, contains(scroller) {
                return scroller
            }
            if contains(scroll.contentView), let tabs = scroll.documentView as? NSStackView,
               let chip = tabs.arrangedSubviews.first(where: contains) as? HarfTabChip {
                return contains(chip.closeButton) ? chip.closeButton : chip.selectButton
            }
        }
        return self
    }

}

@MainActor
final class HarfTabChip: NSView {
    let selectButton: NSButton
    let closeButton: NSButton
    private var labelWidth: NSLayoutConstraint!

    init(number: Int, target: AnyObject, select: Selector, close: Selector) {
        selectButton = NSButton(title: "", target: target, action: select)
        closeButton = chromeButton("xmark", label: "Close Tab", target: target, action: close)
        super.init(frame: .zero)
        wantsLayer = true
        selectButton.isBordered = false
        selectButton.lineBreakMode = .byTruncatingMiddle
        labelWidth = selectButton.widthAnchor.constraint(equalToConstant: 75)
        selectButton.tag = number
        closeButton.tag = number
        closeButton.contentTintColor = HarfPalette.muted
        let controls = NSStackView(views: [selectButton, closeButton])
        controls.alignment = .centerY
        controls.spacing = 3
        controls.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 1)
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor),
            controls.topAnchor.constraint(equalTo: topAnchor),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor),
            selectButton.heightAnchor.constraint(equalToConstant: 30),
            labelWidth
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(title: String, position: Int, selected: Bool, unread: Bool) {
        selectButton.contentTintColor = HarfPalette.text
        closeButton.contentTintColor = HarfPalette.muted
        layer?.backgroundColor = (selected ? HarfPalette.raised : HarfPalette.chrome).cgColor
        layer?.borderColor = (selected ? HarfPalette.stroke : NSColor.clear).cgColor
        layer?.borderWidth = selected ? 1 : 0
        let label = NSMutableAttributedString(string: "\(position)   ", attributes: [
            .foregroundColor: HarfPalette.muted,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        ])
        label.append(NSAttributedString(string: "●  ", attributes: [
            .foregroundColor: unread ? HarfPalette.accent : NSColor.clear,
            .font: NSFont.systemFont(ofSize: 8)
        ]))
        label.append(NSAttributedString(string: title, attributes: [
            .foregroundColor: selected ? HarfPalette.text : HarfPalette.muted,
            .font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .medium)
        ]))
        selectButton.attributedTitle = label
        labelWidth.constant = min(220, max(58, ceil(label.size().width) + 8))
        selectButton.toolTip = title
        selectButton.setAccessibilityLabel(title + (unread ? ", new output" : ""))
        selectButton.setAccessibilityValue(selected ? "Selected" : "")
        closeButton.toolTip = "Close \(title)"
        closeButton.setAccessibilityLabel("Close \(title)")
    }

}

@MainActor
final class HarfSplitView: NSSplitView {
    override var dividerColor: NSColor { HarfPalette.stroke }

    func detach(_ view: NSView) {
        removeArrangedSubview(view)
        view.removeFromSuperview()
    }

    func balance() {
        adjustSubviews()
        let length = isVertical ? bounds.width : bounds.height
        if arrangedSubviews.count == 2, length > dividerThickness {
            setPosition((length - dividerThickness) / 2, ofDividerAt: 0)
        }
    }
}

@MainActor
final class HarfPaneFrame: NSView {
    let terminal: HarfTerminalView
    private let header = NSView()
    private let label = NSTextField(labelWithString: "")
    private var closeButton: NSButton!
    private var headerHeight: NSLayoutConstraint!
    var onClose: (() -> Void)?

    init(terminal: HarfTerminalView) {
        self.terminal = terminal
        super.init(frame: terminal.frame)
        header.wantsLayer = true
        closeButton = chromeButton("xmark", label: "Close Pane", target: self, action: #selector(closePane))
        label.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        terminal.marks.clipsToBounds = true
        terminal.marks.toolTip = "Click a mark to select command output. ⌘-click to copy."
        for view in [header, terminal, terminal.marks] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        header.addSubview(label)
        header.addSubview(closeButton)
        headerHeight = header.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            headerHeight,
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -4),
            closeButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -3),
            closeButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            terminal.topAnchor.constraint(equalTo: header.bottomAnchor),
            terminal.bottomAnchor.constraint(equalTo: bottomAnchor),
            terminal.marks.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminal.marks.widthAnchor.constraint(equalToConstant: CommandMarks.width),
            terminal.marks.topAnchor.constraint(equalTo: terminal.topAnchor),
            terminal.marks.bottomAnchor.constraint(equalTo: terminal.bottomAnchor),
            terminal.leadingAnchor.constraint(equalTo: terminal.marks.trailingAnchor),
            terminal.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        header.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(number: Int, split: Bool, active: Bool) {
        header.isHidden = !split
        headerHeight.constant = split ? 28 : 0
        header.layer?.backgroundColor = (active ? HarfPalette.raised : HarfPalette.chrome).cgColor
        label.stringValue = "Pane \(number)" + (terminal.command.summary.map { " · " + $0 } ?? "")
        closeButton.setAccessibilityLabel("Close Pane \(number)")
        closeButton.toolTip = "Close Pane \(number)"
        closeButton.contentTintColor = HarfPalette.text
        label.font = .monospacedSystemFont(ofSize: 12, weight: active ? .bold : .regular)
        label.setAccessibilityLabel(label.stringValue + (active ? ", focused" : ""))
        label.textColor = active ? HarfPalette.accent : HarfPalette.muted
    }

    @objc private func closePane() { onClose?() }
}
