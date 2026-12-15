import AppKit
import SwiftTerm

final class HarfTerminalView: LocalProcessTerminalView {
    private(set) var command = ShellCommand.unavailable
    let marks = CommandMarks()
    private var observation: TerminalOscObservation?
    var onCommandChange: ((ShellCommand?) -> Void)?
    private var navigatedPrompt: Int?
    var idleTitle: String?
    private(set) var titleGeneration = 0

    let monitor = ShellCommandMonitor()

    var canInsertHistory: Bool {
        process.running && command.atPrompt && canBrowseCommands &&
            !TerminalSessionTitle.hasRunningCommand(shellPID: process.shellPid)
    }

    private func observeCommands() {
        marks.terminal = self
        observation = observeOscEvents(codes: [133]) { [weak self, monitor] event in
            guard monitor.record(event) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.observation != nil else { return }
                let update = monitor.take()
                self.marks.receive(update.marks)
                self.command = update.command
                self.navigatedPrompt = nil
                self.idleTitle = nil
                self.titleGeneration &+= 1
                self.onCommandChange?(update.longCompletion)
            }
        }
    }

    func stopObservingCommands() {
        monitor.clearHistory(enabled: false)
        marks.reset()
        observation = nil
        onCommandChange = nil
        command = .unavailable
        idleTitle = nil
        titleGeneration &+= 1
    }

    var onFocus: (() -> Void)?
    var addWorkspaceMenuItems: ((NSMenu) -> Void)?
    private var suppressRightMouseUp = false

    override init(frame: NSRect, font: NSFont? = nil, options: TerminalOptions) {
        super.init(frame: frame, font: font, options: options)
        terminalDelegate = HarfTerminalDelegate.shared
        registerForDraggedTypes([.fileURL])
        observeCommands()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        terminalDelegate = HarfTerminalDelegate.shared
        registerForDraggedTypes([.fileURL])
        observeCommands()
    }

    func updatePreferences(from previous: TerminalPreferences, to next: TerminalPreferences) {
        if previous.cursor != next.cursor { setCursorStyle(next.cursor) }
        guard previous.scrollback != next.scrollback else { return }
        if next.scrollback < previous.scrollback,
           let snapshot = terminalContentSnapshot(region: .rows(0..<0), buffer: .normal),
           snapshot.liveTopRow - snapshot.capturedRange.lowerBound > next.scrollback {
            navigatedPrompt = nil
            selectNone()
            marks.reset()
        }
        changeScrollback(next.scrollback == 0 ? nil : next.scrollback)
    }

    var canBrowseCommands: Bool {
        terminalInputStateSnapshot()?.isAlternateBuffer == false && command != .unavailable
    }

    // SwiftTerm searches from the viewport top. Multiple recent commands can
    // share the last viewport, where scrollTo clamps to the same top row.
    @discardableResult
    func navigateCommand(previous: Bool) -> Bool {
        guard canBrowseCommands else { return false }
        let snapshot = terminalStateSnapshot()
        let top = snapshot.viewportRow
        let end = top + snapshot.dimensions.rows
        let current = navigatedPrompt.flatMap { (top..<end).contains($0) ? $0 : nil }
        let atBottom = scrollPosition == 1 || scrollThumbsize >= 1
        let target: Int?
        if previous {
            let limit = current ?? (atBottom ? end : top)
            target = (top..<limit).reversed().first { semanticCommandOutputRows(forPromptAt: $0) != nil }
                ?? previousSemanticPromptRow()
        } else if let current, atBottom {
            target = ((current + 1)..<end).first { semanticCommandOutputRows(forPromptAt: $0) != nil }
        } else {
            target = atBottom ? nil : nextSemanticPromptRow()
        }
        guard let target else {
            if !previous, navigatedPrompt != nil {
                navigatedPrompt = nil
                selectNone()
                scroll(toPosition: 1)
                return true
            }
            return false
        }
        scrollTo(row: target)
        navigatedPrompt = target
        if !selectSemanticCommandOutput(forPromptAt: target) { selectNone() }
        return true
    }

    @discardableResult
    func copyLatestOutput(to pasteboard: NSPasteboard = .general) -> Bool {
        copyOutput(at: nil, to: pasteboard)
    }

    @discardableResult
    func copyOutput(at prompt: Int?, to pasteboard: NSPasteboard) -> Bool {
        guard selectSemanticCommandOutput(forPromptAt: prompt), let text = getSelection(), !text.isEmpty else { return false }
        navigatedPrompt = nil
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    func runFindAction(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    func closeSession() {
        stopObservingCommands()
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

    func focusFromPointer() {
        if window?.makeFirstResponder(self) == true { onFocus?() }
    }

    // Limit custom resolution to the synchronous policy check for a visible
    // path. Hover previews and explicit OSC 8 links retain SwiftTerm's policy.
    private var clickedPathResolver: ((String) -> TerminalLocalLinkResolution)?

    override func resolveLocalLink(_ link: String, shellDirectory: URL?) -> TerminalLocalLinkResolution {
        clickedPathResolver?(link) ?? .useDefault
    }

    var openFileLink: (TerminalFileLink) -> Void = { $0.open() }

    func openLink(_ request: TerminalLinkRequest) {
        guard !request.isExplicit else { request.openDefault(); return }
        var local = false
        var location: TerminalFileLink?
        clickedPathResolver = { [self] link in
            local = true
            let directory = process.running ? TerminalSessionTitle.workingDirectory(shellPID: process.shellPid) : nil
            location = TerminalFileLink(link, directory: directory)
            guard let location else { return .blocked }
            return .file(location.file)
        }
        let allowed = request.isAllowedByDefaultPolicy()
        clickedPathResolver = nil
        guard local else { request.openDefault(); return }
        guard allowed, let location else { NSSound.beep(); return }
        openFileLink(location)
    }

    override func mouseDown(with event: NSEvent) {
        navigatedPrompt = nil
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

// LocalProcessTerminalView's clipboard methods are not overridable. Keep
// explicit AppKit copy/paste separate from terminal-originated OSC 52 requests.
@MainActor
private final class HarfTerminalDelegate: TerminalViewDelegate {
    static let shared = HarfTerminalDelegate()

    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        (source as? HarfTerminalView)?.openLink(request)
    }

    func clipboardRead(source: TerminalView) -> Data? { nil }
    func clipboardCopy(source: TerminalView, content: Data) {}

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        (source as? HarfTerminalView)?.send(source: source, data: data)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        (source as? HarfTerminalView)?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }

    func notification(source: TerminalView, title: String, body: String) {
        (source as? HarfTerminalView)?.notification(source: source, title: title, body: body)
    }

    func bell(source: TerminalView, style: BellStyle) {
        (source as? HarfTerminalView)?.bell(source: source, style: style)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {
        (source as? HarfTerminalView)?.marks.refresh()
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
        (source as? HarfTerminalView)?.marks.refresh()
    }
}
