import AppKit
import SwiftTerm

final class HarfTerminalView: LocalProcessTerminalView {
    var onFocus: (() -> Void)?
    var addWorkspaceMenuItems: ((NSMenu) -> Void)?
    private var suppressRightMouseUp = false

    override init(frame: NSRect, font: NSFont? = nil, options: TerminalOptions) {
        super.init(frame: frame, font: font, options: options)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    func runFindAction(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    func closeSession() {
        setProcessOutputHandler(nil)
        processDelegate = nil
        runFindAction(.hideFindInterface)
        terminate()
        closeUIWhenIdle()
    }

    private func closeUIWhenIdle() {
        guard !updateUiClosed() else { return }
        // SwiftTerm keeps the renderer attached while committed GPU work is outstanding.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.closeUIWhenIdle() }
    }

    private func focusFromPointer() {
        if window?.makeFirstResponder(self) == true { onFocus?() }
    }

    override func mouseDown(with event: NSEvent) {
        focusFromPointer()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            suppressRightMouseUp = true
            if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
        } else {
            suppressRightMouseUp = false
            super.rightMouseDown(with: event)
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        if suppressRightMouseUp {
            suppressRightMouseUp = false
        } else {
            super.rightMouseUp(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        focusFromPointer()
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, key: String = "") {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
        }
        add("Copy", #selector(copy(_:)), key: "c")
        add("Paste", #selector(paste(_:)), key: "v")
        add("Select All", #selector(selectAll(_:)), key: "a")
        if selectedWebURL != nil { add("Open Selected Link", #selector(openSelectedLink)) }
        menu.addItem(.separator())
        let find = menu.addItem(withTitle: "Find…", action: #selector(performTextFinderAction(_:)), keyEquivalent: "f")
        find.target = self
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        addWorkspaceMenuItems?(menu)
        return menu
    }

    private var selectedWebURL: URL? {
        guard let value = getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), url.host != nil else { return nil }
        return url
    }

    @objc private func openSelectedLink() {
        if let selectedWebURL { TerminalView.openDefaultLink(selectedWebURL.absoluteString) }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard process.running else { return [] }
        let acceptsFiles = sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        )
        if acceptsFiles {
            layer?.borderWidth = 2
            layer?.borderColor = HarfPalette.accent.cgColor
        }
        return acceptsFiles ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        layer?.borderWidth = 0
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { layer?.borderWidth = 0 }
        guard process.running,
              let urls = sender.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
              ) as? [URL],
              let text = escapedFilePaths(urls) else { return false }
        focusFromPointer()
        pasteText(text + " ")
        return true
    }

}

func escapedFilePaths(_ urls: [URL]) -> String? {
    guard !urls.isEmpty else { return nil }
    var paths: [String] = []
    for url in urls {
        let path = url.path(percentEncoded: false)
        guard url.isFileURL, path.hasPrefix("/"),
              !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            return nil
        }
        paths.append("'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'")
    }
    return paths.joined(separator: " ")
}
