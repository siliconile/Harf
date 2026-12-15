import AppKit

struct KeyBinding: Equatable, Codable {
    let key: String
    private let flags: UInt
    var modifiers: NSEvent.ModifierFlags { .init(rawValue: flags) }
    static let mask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
        self.key = key
        flags = modifiers.intersection(Self.mask).rawValue
    }

    init(event: NSEvent) {
        self.init(event.charactersIgnoringModifiers?.lowercased() ?? "", event.modifierFlags)
    }

    static let special = ["\r": "Return", "\t": "Tab", "\u{F700}": "↑", "\u{F701}": "↓",
                          "\u{F702}": "←", "\u{F703}": "→"]
    var label: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result + (Self.special[key] ?? key.uppercased())
    }

    func apply(to item: NSMenuItem) {
        item.keyEquivalent = modifiers.contains(.shift) ? key.uppercased() : key
        item.keyEquivalentModifierMask = modifiers
    }
}

enum ShortcutAction: String, CaseIterable {
    case newWindow, newTab, closePane, closeTab, nextTab, previousTab
    case splitRight, splitBelow, focusPane, zoomPane
    case palette, find, findNext, findPrevious, history, previousCommand, nextCommand, copyOutput

    var definition: (title: String, binding: KeyBinding) {
        switch self {
        case .newWindow: ("New Window", .init("n"))
        case .newTab: ("New Tab", .init("t"))
        case .closePane: ("Close Pane or Tab", .init("w"))
        case .closeTab: ("Close Tab", .init("w", [.command, .shift]))
        case .nextTab: ("Next Tab", .init("\t", .control))
        case .previousTab: ("Previous Tab", .init("\t", [.control, .shift]))
        case .splitRight: ("Split Right", .init("d"))
        case .splitBelow: ("Split Below", .init("d", [.command, .shift]))
        case .focusPane: ("Focus Next Pane", .init("\u{F703}", [.command, .option]))
        case .zoomPane: ("Zoom Pane", .init("\r", [.command, .shift]))
        case .palette: ("Command Palette…", .init("p", [.command, .shift]))
        case .find: ("Find…", .init("f"))
        case .findNext: ("Find Next", .init("g"))
        case .findPrevious: ("Find Previous", .init("g", [.command, .shift]))
        case .history: ("Command History…", .init("r", [.command, .shift]))
        case .previousCommand: ("Previous Command", .init("\u{F700}", [.command, .option]))
        case .nextCommand: ("Next Command", .init("\u{F701}", [.command, .option]))
        case .copyOutput: ("Copy Latest Output", .init("c", [.command, .shift]))
        }
    }
}

struct KeyboardShortcuts: Equatable {
    private static let key = "shortcuts.v1"
    private var overrides: [String: KeyBinding] = [:]

    subscript(action: ShortcutAction) -> KeyBinding {
        overrides[action.rawValue] ?? action.definition.binding
    }

    func error(for binding: KeyBinding, action: ShortcutAction) -> String? {
        let key = binding.key
        if binding != action.definition.binding {
            guard binding.modifiers.intersection(KeyBinding.mask) == binding.modifiers,
                  binding.modifiers.contains(.command),
                  (key.utf8.count == 1 && "abcdefghijklmnopqrstuvwxyz0123456789".contains(key))
                    || (KeyBinding.special[key] != nil && key != "\t") else {
                return "Use ⌘ with a letter, number, arrow or Return."
            }
            if binding.modifiers == .command && "qacvhm0123456789".contains(key)
                || binding == KeyBinding("f", [.command, .control]) {
                return "Reserved by Harf or macOS."
            }
        }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && self[$0] == binding }) {
            return "Already used by \(other.definition.title)"
        }
        return nil
    }

    mutating func assign(_ binding: KeyBinding, to action: ShortcutAction) -> String? {
        if let problem = error(for: binding, action: action) { return problem }
        overrides[action.rawValue] = binding == action.definition.binding ? nil : binding
        return nil
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(overrides), forKey: Self.key)
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let values = try? JSONDecoder().decode([String: KeyBinding].self, from: data) else { return Self() }
        var result = Self(overrides: values)
        // Keep user bindings that predate these default shortcuts.
        for action in [ShortcutAction.newWindow, .palette] where values[action.rawValue] == nil
            && values.values.contains(action.definition.binding) {
            let key = action.definition.binding.key
            let alternatives = [KeyBinding(key, [.command, .shift]), KeyBinding(key, [.command, .option])]
                + "abcdefghijklmnopqrstuvwxyz".map { KeyBinding(String($0), [.command, .control]) }
            for binding in alternatives {
                if result.assign(binding, to: action) == nil { break }
            }
        }
        // Validate the final set together so swapped bindings survive a relaunch.
        for action in ShortcutAction.allCases where result.error(for: result[action], action: action) != nil {
            return Self()
        }
        return result
    }
}

@MainActor
final class ShortcutEditor: NSObject {
    private(set) var draft = KeyboardShortcuts()
    private var buttons: [NSButton] = []
    private var recording: Int?
    private let hint = NSTextField(labelWithString: "")
    private let instructions = "Click a shortcut, then press a new combination with ⌘."

    func makeView(shortcuts: KeyboardShortcuts) -> NSView {
        draft = shortcuts
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 6
        stack.edgeInsets = .init(top: 4, left: 12, bottom: 4, right: 12)
        hint.textColor = .secondaryLabelColor
        for (index, action) in ShortcutAction.allCases.enumerated() {
            let button = NSButton(title: "", target: self, action: #selector(record(_:)))
            button.tag = index
            button.setAccessibilityLabel(action.definition.title)
            buttons.append(button)
            let label = NSTextField(labelWithString: action.definition.title)
            label.widthAnchor.constraint(equalToConstant: 210).isActive = true
            button.widthAnchor.constraint(equalToConstant: 152).isActive = true
            stack.addArrangedSubview(NSStackView(views: [label, button]))
        }
        let reset = NSButton(title: "Restore Defaults", target: self, action: #selector(resetAll))
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false
        stack.setFrameSize(stack.fittingSize)
        scroll.documentView = stack
        scroll.heightAnchor.constraint(equalToConstant: 270).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 436).isActive = true
        let page = NSStackView(views: [hint, scroll, reset])
        page.orientation = .vertical
        page.spacing = 10
        refresh()
        return page
    }

    func scrollToStart() {
        if let first = buttons.first { first.scrollToVisible(first.bounds) }
    }

    func stopRecording() {
        recording = nil
        refresh()
    }

    private func refresh() {
        hint.stringValue = recording == nil ? instructions : "Press a shortcut or Esc to stop recording."
        for (index, button) in buttons.enumerated() {
            button.title = recording == index ? "Press keys…" : draft[ShortcutAction.allCases[index]].label
        }
    }

    @objc private func record(_ sender: NSButton) {
        recording = recording == sender.tag ? nil : sender.tag
        refresh()
    }

    func capture(_ event: NSEvent) -> Bool {
        guard let recording, event.type == .keyDown else { return false }
        if event.isARepeat { return true }
        if event.keyCode != 53, let problem = draft.assign(KeyBinding(event: event), to: ShortcutAction.allCases[recording]) {
            hint.stringValue = problem
            return true
        }
        self.recording = nil
        refresh()
        return true
    }

    @objc private func resetAll() {
        recording = nil
        draft = KeyboardShortcuts()
        refresh()
    }
}
