import AppKit

@MainActor
final class WorkspaceMenu: NSObject {
    static let key = "namedWorkspaces.v1"
    private let defaults: UserDefaults
    private let capture: (Bool) -> [WorkspaceSession]
    private let open: ([WorkspaceSession]) -> Void
    private weak var menu: NSMenu?
    var runAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }

    init(defaults: UserDefaults, capture: @escaping (Bool) -> [WorkspaceSession],
         open: @escaping ([WorkspaceSession]) -> Void) {
        self.defaults = defaults
        self.capture = capture
        self.open = open
    }

    // Keep each layout encoded until the user opens it.
    private var layouts: [String: Data] {
        get { defaults.dictionary(forKey: Self.key) as? [String: Data] ?? [:] }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: Self.key) }
            else { defaults.set(newValue, forKey: Self.key) }
            if let menu { install(in: menu) }
        }
    }

    func install(in menu: NSMenu) {
        self.menu = menu
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, to parent: NSMenu, name: String? = nil) {
            let item = parent.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = name
        }
        add("Save Current Window…", #selector(saveWindow), to: menu)
        add("Save All Windows…", #selector(saveAll), to: menu)
        menu.addItem(.separator())
        let names = layouts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if names.isEmpty {
            menu.addItem(withTitle: "No Saved Workspaces", action: nil, keyEquivalent: "").isEnabled = false
        }
        for name in names {
            let submenu = NSMenu(title: name)
            add("Open in New Windows", #selector(restore(_:)), to: submenu, name: name)
            add("Rename…", #selector(rename(_:)), to: submenu, name: name)
            submenu.addItem(.separator())
            add("Delete…", #selector(deleteLayout(_:)), to: submenu, name: name)
            menu.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = submenu
        }
    }

    private func prompt(_ title: String, existing: String? = nil) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Enter a workspace name of up to 80 characters."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = existing ?? ""
        field.setAccessibilityLabel("Workspace name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: existing == nil ? "Save" : "Rename")
        alert.addButton(withTitle: "Cancel")
        while runAlert(alert) == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...80).contains(name.count), !name.contains(where: { $0.isNewline }),
                  name.rangeOfCharacter(from: .controlCharacters) == nil else {
                alert.informativeText = "Use 1 to 80 characters on a single line."
                continue
            }
            if let existing, existing != name, layouts[name] != nil {
                alert.informativeText = "That name is already in use. Choose a different name."
                continue
            }
            return name
        }
        return nil
    }

    private func confirm(_ action: String, name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "\(action) workspace “\(name)”?"
        alert.informativeText = "This affects only the saved layout. Open sessions will keep running."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: action).hasDestructiveAction = true
        return runAlert(alert) == .alertSecondButtonReturn
    }

    private func report(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        _ = runAlert(alert)
    }

    @objc private func saveWindow() { save(all: false) }
    @objc private func saveAll() { save(all: true) }

    private func save(all: Bool) {
        guard let name = prompt(all ? "Save All Windows" : "Save Current Window"),
              layouts[name] == nil || confirm("Replace", name: name) else { return }
        let sessions = capture(all)
        guard !sessions.isEmpty, sessions.allSatisfy(\.valid),
              let data = try? JSONEncoder().encode(sessions) else {
            report("Couldn’t save the workspace.")
            return
        }
        layouts[name] = data
    }

    @objc private func restore(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let data = layouts[name],
              let sessions = try? JSONDecoder().decode([WorkspaceSession].self, from: data),
              !sessions.isEmpty, sessions.allSatisfy(\.valid) else {
            report("This workspace contains an invalid layout.")
            return
        }
        open(sessions)
    }

    @objc private func rename(_ sender: NSMenuItem) {
        var saved = layouts
        guard let name = sender.representedObject as? String, let data = saved[name],
              let updated = prompt("Rename Workspace", existing: name), updated != name else { return }
        saved.removeValue(forKey: name)
        saved[updated] = data
        layouts = saved
    }

    @objc private func deleteLayout(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, confirm("Delete", name: name) else { return }
        layouts[name] = nil
    }
}
