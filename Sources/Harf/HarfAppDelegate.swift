import AppKit
import SwiftTerm

@MainActor
final class HarfAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, LocalProcessTerminalViewDelegate, NSMenuItemValidation {
    private var window: NSWindow?
    private var approvedWindowClose = false
    private var pendingOpenDirectories: [String] = []
    private let terminalContainer = NSView()
    private let tabStrip = HarfTabStrip()
    private let titleDivider = NSView()
    private var newTabButton: NSButton?
    private var tabViewportWidth: NSLayoutConstraint?
    private let singleTabTitle = NSTextField(labelWithString: "Harf")
    private let tabScroll = NSScrollView()
    private let tabButtons = NSStackView()
    private var tabChips: [Int: HarfTabChip] = [:]
    private var titleRefresh: Task<Void, Never>?
    private var updatingTitles = false
    private(set) var tabs: [TerminalTab] = []
    private(set) var selectedTab: TerminalTab?
    private var nextTabNumber = 1
    private var metalEnabled = false
    private let notifications = HarfNotifications()
    private var changingNotificationPermission = false
    private let updater = HarfUpdater()
    private var updateMenuItem: NSMenuItem?
    private var automaticUpdatesMenuItem: NSMenuItem?
    private let inheritedEnvironment: [String: String]
    private let colorDefaults: UserDefaults
    private let runCloseAlert: (NSAlert) -> NSApplication.ModalResponse
    private var terminalColors: TerminalColorSettings

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         colorDefaults: UserDefaults = .standard,
         runCloseAlert: @escaping (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
        inheritedEnvironment = environment
        self.colorDefaults = colorDefaults
        self.runCloseAlert = runCloseAlert
        terminalColors = TerminalColorSettings.load(from: colorDefaults)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        updater.onStateChange = { [weak self] in self?.refreshUpdateMenu() }
        updater.startAutomaticChecks()
        notifications.restorePresentationDelegate()
        HarfPalette.apply(terminalColors.scheme)
        createWindow()
        if pendingOpenDirectories.isEmpty {
            addTab(nil)
        } else {
            for directory in pendingOpenDirectories { addTab(in: directory) }
            pendingOpenDirectories.removeAll()
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        updateTitleRefresh()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        var seen = Set<String>()
        let directories = urls.compactMap { url -> String? in
            guard url.isFileURL else { return nil }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
            let directory = isDirectory.boolValue ? url : url.deletingLastPathComponent()
            let path = directory.standardizedFileURL.path
            return seen.insert(path).inserted ? path : nil
        }
        guard !directories.isEmpty else { return }
        guard let window else {
            pendingOpenDirectories.append(contentsOf: directories)
            return
        }
        for directory in directories { addTab(in: directory) }
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        application.activate()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        approvedWindowClose = confirmClosing(tabs.flatMap(\.panes), action: "Close Window")
        return approvedWindowClose
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if approvedWindowClose || updater.isRelaunching { return .terminateNow }
        return confirmClosing(tabs.flatMap(\.panes), action: "Quit Harf") ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        updater.stopAutomaticChecks()
        titleRefresh?.cancel()
        titleRefresh = nil
        for tab in tabs { tab.close() }
    }

    func windowDidMiniaturize(_ notification: Notification) { updateTitleRefresh() }
    func windowDidDeminiaturize(_ notification: Notification) { updateTitleRefresh() }
    func applicationDidHide(_ notification: Notification) { updateTitleRefresh() }
    func applicationDidUnhide(_ notification: Notification) { updateTitleRefresh() }

    private func createWindow() {
        let frame = NSRect(x: 0, y: 0, width: 840, height: 520)
        let window = HarfWindow(contentRect: frame, styleMask: [
            .titled, .closable, .miniaturizable, .resizable, .fullSizeContentView
        ], backing: .buffered, defer: false)
        window.title = "Harf"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = HarfPalette.chrome
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 555, height: 250)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.onSplitShortcut = { [weak self] sideBySide in
            guard let self, self.canSplit else { return false }
            self.splitSelectedTab(sideBySide: sideBySide)
            return true
        }

        window.onZoomShortcut = { [weak self] in
            guard let self, (self.selectedTab?.panes.count ?? 0) > 1 else { return false }
            self.togglePaneZoom(nil)
            return true
        }

        let content = NSView(frame: frame)
        content.wantsLayer = true
        content.layer?.backgroundColor = HarfPalette.canvas.cgColor
        let strip = tabStrip
        window.tabStrip = strip
        strip.onNewTab = { [weak self] in self?.addTab(nil) }
        strip.wantsLayer = true
        strip.layer?.backgroundColor = HarfPalette.chrome.cgColor
        let divider = titleDivider
        divider.wantsLayer = true
        divider.layer?.backgroundColor = HarfPalette.stroke.cgColor

        let newTab = chromeButton("plus", label: "New Tab (⌘T)", target: self, action: #selector(addTab(_:)))
        newTabButton = newTab
        let search = chromeButton("magnifyingglass", label: "Find (⌘F)", target: self, action: #selector(showFind(_:)))
        let options = chromeButton("gearshape", label: "Terminal Options", target: self, action: #selector(showOptions(_:)))
        strip.titleButtons = [newTab, search, options]
        strip.tabScroll = tabScroll
        let tools = NSStackView(views: [search, options])
        tools.orientation = .horizontal
        tools.alignment = .centerY
        tools.spacing = 6
        singleTabTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        singleTabTitle.textColor = HarfPalette.muted
        tools.translatesAutoresizingMaskIntoConstraints = false

        tabButtons.orientation = .horizontal
        tabButtons.alignment = .centerY
        tabButtons.spacing = 5
        tabButtons.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 2)
        tabScroll.documentView = tabButtons
        tabScroll.drawsBackground = false
        tabScroll.hasHorizontalScroller = true
        tabScroll.autohidesScrollers = true
        tabScroll.scrollerStyle = .overlay
        tabScroll.horizontalScrollElasticity = .none

        for view in [strip, divider, terminalContainer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        for view in [tabScroll, newTab, tools, singleTabTitle] {
            view.translatesAutoresizingMaskIntoConstraints = false
            strip.addSubview(view)
        }
        tabScroll.isHidden = true
        newTab.isHidden = true
        let viewportWidth = tabScroll.widthAnchor.constraint(equalToConstant: 0)
        viewportWidth.priority = .defaultHigh
        tabViewportWidth = viewportWidth
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: content.topAnchor),
            strip.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            strip.heightAnchor.constraint(equalToConstant: 36),
            tabScroll.leadingAnchor.constraint(equalTo: strip.leadingAnchor, constant: HarfTabStrip.windowControlsWidth),
            tabScroll.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            tabScroll.heightAnchor.constraint(equalToConstant: 34),
            viewportWidth,
            newTab.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            newTab.leadingAnchor.constraint(equalTo: tabScroll.trailingAnchor),
            newTab.trailingAnchor.constraint(lessThanOrEqualTo: tools.leadingAnchor, constant: -6),
            tools.trailingAnchor.constraint(equalTo: strip.trailingAnchor, constant: -8),
            tools.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            singleTabTitle.centerXAnchor.constraint(equalTo: strip.centerXAnchor),
            singleTabTitle.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            divider.topAnchor.constraint(equalTo: strip.bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            divider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            terminalContainer.topAnchor.constraint(equalTo: divider.bottomAnchor),
            terminalContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            terminalContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            terminalContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        window.contentView = content
        content.layoutSubtreeIfNeeded()
        window.center()
        self.window = window
    }

    @objc func addTab(_ sender: Any?) {
        let directory = selectedTab?.focusedPane.flatMap { TerminalSessionTitle.workingDirectory(shellPID: $0.process.shellPid) }
        addTab(in: directory)
    }

    private func addTab(in directory: String?) {
        let tab = TerminalTab(number: nextTabNumber)
        nextTabNumber += 1
        tabs.append(tab)
        let chip = HarfTabChip(number: tab.number, target: self,
                               select: #selector(selectTabButton(_:)), close: #selector(closeTabButton(_:)))
        let menu = NSMenu()
        addItem("Rename Tab…", to: menu, action: #selector(renameTab(_:))).tag = tab.number
        addItem("Close Tab", to: menu, action: #selector(closeTabButton(_:))).tag = tab.number
        chip.menu = menu
        chip.selectButton.menu = menu
        chip.closeButton.menu = menu
        tabChips[tab.number] = chip
        tabButtons.addArrangedSubview(chip)
        selectTab(tab)
        startPane(in: tab, directory: directory)
    }

    @objc private func selectTabButton(_ sender: NSButton) {
        guard let tab = tabs.first(where: { $0.number == sender.tag }) else { return }
        selectTab(tab)
    }

    private func selectTab(_ tab: TerminalTab) {
        guard selectedTab !== tab else {
            focus(tab.focusedPane, in: tab)
            return
        }
        if let previous = selectedTab {
            previous.lastFocusedPane = previous.focusedPane
            watchBackgroundOutput(in: previous)
            for pane in previous.panes {
                pane.runFindAction(.hideFindInterface)
                if pane.isUsingMetalRenderer { try? pane.setUseMetal(false) }
            }
            previous.view.removeFromSuperview()
        }

        selectedTab = tab
        tab.activity.setHidden(false)
        tab.hasUnreadOutput = false
        for pane in tab.panes { pane.setProcessOutputHandler(nil) }
        if tab.view.superview == nil {
            tab.view.frame = terminalContainer.bounds
            terminalContainer.addSubview(tab.view)
            tab.split.adjustSubviews()
        }
        applyRenderer(to: tab)
        focus(tab.focusedPane, in: tab)
        refreshTabButtons()
        refreshPaneControls()
        if let chip = tabChips[tab.number] {
            _ = tabButtons.scrollToVisible(chip.frame)
        }
    }

    private func refreshTabButtons() {
        let visible = tabs.count > 1
        tabScroll.isHidden = !visible
        newTabButton?.isHidden = !visible
        singleTabTitle.isHidden = visible
        updateTitleRefresh()
        for tab in tabs { updateTabButton(tab) }
        tabButtons.layoutSubtreeIfNeeded()
        let width = tabButtons.fittingSize.width
        tabButtons.setFrameSize(NSSize(width: width, height: 34))
        tabViewportWidth?.constant = width
        tabStrip.layoutSubtreeIfNeeded()
    }

    private func updateTabButton(_ tab: TerminalTab) {
        guard let chip = tabChips[tab.number],
              let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        let position = index + 1
        chip.update(title: tab.title, position: position, selected: tab === selectedTab, unread: tab.hasUnreadOutput)
        chip.selectButton.toolTip = if position <= 9 {
            "\(tab.fullTitle) (⌘\(position))"
        } else {
            tab.fullTitle
        }
    }

    private func refreshPaneControls() {
        selectedTab?.updatePaneHeaders()
    }

    private func updateTitleRefresh() {
        guard tabs.count > 1, let window, window.isVisible,
              !window.isMiniaturized, !NSApp.isHidden else {
            titleRefresh?.cancel()
            titleRefresh = nil
            return
        }
        guard titleRefresh == nil else { return }
        titleRefresh = Task { [weak self] in
            while !Task.isCancelled {
                self?.updateSessionTitles()
                do {
                    try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(200))
                } catch {
                    return
                }
            }
        }
    }

    private func updateSessionTitles() {
        guard titleRefresh != nil, !updatingTitles else { return }
        let pids = Set(tabs.compactMap { tab -> Int32? in
            guard tab.customTitle == nil else { return nil }
            return tab.focusedPane?.process.shellPid
        }).filter { $0 > 0 }
        guard !pids.isEmpty else { return }
        updatingTitles = true
        Task {
            let titles = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: pids.compactMap { pid in
                    TerminalSessionTitle.read(shellPID: pid).map { (pid, $0) }
                })
            }.value
            updatingTitles = false
            guard titleRefresh != nil else { return }
            var changed = false
            for tab in tabs {
                guard tab.customTitle == nil, let pid = tab.focusedPane?.process.shellPid,
                      let title = titles[pid], tab.sessionTitle != title else { continue }
                tab.sessionTitle = title
                changed = true
            }
            if changed { refreshTabButtons() }
        }
    }

    private func watchBackgroundOutput(in tab: TerminalTab) {
        let activity = tab.activity
        activity.setHidden(true)
        for pane in tab.panes {
            pane.setProcessOutputHandler { [weak self, weak tab] in
                guard let generation = activity.recordOutput() else { return }
                Task { @MainActor in
                    guard let self, let tab, self.selectedTab !== tab,
                          activity.isCurrent(generation) else { return }
                    for pane in tab.panes { pane.setProcessOutputHandler(nil) }
                    tab.hasUnreadOutput = true
                    self.updateTabButton(tab)
                }
            }
        }
    }

    private func startPane(in tab: TerminalTab, after source: HarfTerminalView? = nil,
                           sideBySide: Bool = true, directory: String? = nil) {
        let pane = makeTerminal(frame: tab.split.bounds, scheme: terminalColors.scheme)
        pane.processDelegate = self
        let frame = tab.append(pane, after: source, sideBySide: sideBySide)
        frame.onClose = { [weak self, weak pane] in
            if let pane { self?.closePane(pane) }
        }
        pane.onFocus = { [weak self, weak tab, weak pane] in
            guard let self, let tab, let pane, self.selectedTab === tab else { return }
            tab.lastFocusedPane = pane
            tab.updatePaneHeaders()
            self.updateSessionTitles()
        }
        pane.addWorkspaceMenuItems = { [weak self] menu in self?.addWorkspaceMenuItems(to: menu) }
        applyRenderer(to: tab)
        focus(pane, in: tab)

        let inherited = inheritedEnvironment
        let preferredShell = inherited["SHELL"] ?? "/bin/zsh"
        let executable = preferredShell.hasPrefix("/") &&
            FileManager.default.isExecutableFile(atPath: preferredShell) ? preferredShell : "/bin/zsh"
        pane.startProcess(
            executable: executable,
            environment: shellEnvironment(from: inherited),
            execName: "-" + URL(fileURLWithPath: executable).lastPathComponent,
            currentDirectory: directory ?? FileManager.default.homeDirectoryForCurrentUser.path
        )
        updateSessionTitles()
    }

    private func focus(_ pane: HarfTerminalView?, in tab: TerminalTab) {
        guard let pane else { return }
        tab.lastFocusedPane = pane
        window?.makeFirstResponder(pane)
        updateSessionTitles()
        refreshPaneControls()
    }

    @objc private func splitRight(_ sender: Any?) { splitSelectedTab(sideBySide: true) }
    @objc private func splitDown(_ sender: Any?) { splitSelectedTab(sideBySide: false) }

    private var canSplit: Bool {
        guard let tab = selectedTab else { return false }
        return !tab.panes.isEmpty && tab.panes.count < TerminalTab.maximumPanes
    }

    private func splitSelectedTab(sideBySide: Bool) {
        guard canSplit, let tab = selectedTab, let source = tab.focusedPane else { return }
        let directory = TerminalSessionTitle.workingDirectory(shellPID: source.process.shellPid)
        tab.restoreZoom()
        startPane(in: tab, after: source, sideBySide: sideBySide, directory: directory)
    }

    @objc private func focusOtherPane(_ sender: Any?) {
        guard let tab = selectedTab, tab.panes.count > 1, let current = tab.focusedPane,
              let index = tab.panes.firstIndex(where: { $0 === current }) else { return }
        tab.restoreZoom()
        focus(tab.panes[(index + 1) % tab.panes.count], in: tab)
    }

    @objc private func togglePaneZoom(_ sender: Any?) {
        guard let tab = selectedTab, tab.panes.count > 1, let pane = tab.focusedPane else { return }
        if tab.isZoomed {
            tab.restoreZoom()
        } else {
            tab.zoomPane(pane)
        }
        focus(pane, in: tab)
    }

    private func confirmClosing(_ panes: [HarfTerminalView], action: String) -> Bool {
        let running = panes.filter {
            $0.process.running && TerminalSessionTitle.hasRunningCommand(shellPID: $0.process.shellPid)
        }.count
        guard running > 0 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = running == 1 ? "A command is still running" : "Commands are still running"
        alert.informativeText = "Closing will end the affected terminal sessions."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: action).hasDestructiveAction = true
        return runCloseAlert(alert) == .alertSecondButtonReturn
    }

    @objc private func closePaneOrTab(_ sender: Any?) {
        guard let tab = selectedTab else { return }
        if tab.panes.count > 1, let pane = tab.focusedPane {
            closePane(pane)
        } else {
            closeTab(sender)
        }
    }

    private func closePane(_ pane: HarfTerminalView) {
        guard let tab = selectedTab, tab.panes.contains(where: { $0 === pane }) else { return }
        if tab.panes.count == 1 {
            removeTab(tab)
        } else {
            guard confirmClosing([pane], action: "Close Pane") else { return }
            let previousFocus = tab.focusedPane
            tab.remove(pane)
            focus(previousFocus === pane ? tab.panes.first : previousFocus, in: tab)
        }
    }

    @objc private func closeFocusedPane(_ sender: Any?) {
        if let pane = selectedTab?.focusedPane { closePane(pane) }
    }

    @objc private func closeTab(_ sender: Any?) {
        if let tab = selectedTab { removeTab(tab) }
    }

    @objc private func closeTabButton(_ sender: Any?) {
        let tag = (sender as? NSControl)?.tag ?? (sender as? NSMenuItem)?.tag
        if let tab = tabs.first(where: { $0.number == tag }) { removeTab(tab) }
    }

    @objc private func renameTab(_ sender: NSMenuItem) {
        guard let tab = tabs.first(where: { $0.number == sender.tag }), let window else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Tab"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 270, height: 24))
        field.stringValue = tab.title
        field.setAccessibilityLabel("Tab name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self, weak tab] response in
            guard response == .alertFirstButtonReturn, let self, let tab else { return }
            let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            tab.customTitle = title.isEmpty ? nil : String(title.prefix(28))
            self.refreshTabButtons()
        }
    }

    private func removeTab(_ tab: TerminalTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        guard tabs.count > 1 else {
            window?.performClose(nil)
            return
        }
        guard confirmClosing(tab.panes, action: "Close Tab") else { return }
        let wasSelected = selectedTab === tab
        if wasSelected { selectedTab = nil }
        tab.close()
        tabs.remove(at: index)
        if let chip = tabChips.removeValue(forKey: tab.number) {
            tabButtons.removeArrangedSubview(chip)
            chip.removeFromSuperview()
        }
        if wasSelected {
            selectTab(tabs[min(index, tabs.count - 1)])
        } else {
            refreshTabButtons()
        }
    }

    private func addWorkspaceMenuItems(to menu: NSMenu) {
        menu.addItem(.separator())
        addItem("New Tab", to: menu, action: #selector(addTab(_:)), key: "t")
        addItem("Split Right", to: menu, action: #selector(splitRight(_:)), key: "d")
        addItem("Split Below", to: menu, action: #selector(splitDown(_:)), key: "d", modifiers: [.command, .shift])
        let zoomTitle = selectedTab?.isZoomed == true ? "Restore Panes" : "Zoom Pane"
        addItem(zoomTitle, to: menu, action: #selector(togglePaneZoom(_:)), key: "\r", modifiers: [.command, .shift])
        let closeTitle = (selectedTab?.panes.count ?? 0) > 1 ? "Close Pane" : "Close Tab"
        addItem(closeTitle, to: menu, action: #selector(closeFocusedPane(_:)), key: "w")
    }

    @objc private func showFind(_ sender: Any?) {
        selectedTab?.focusedPane?.runFindAction(.showFindInterface)
    }

    @objc private func showColorSchemes(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        let editor = TerminalColorEditor(settings: terminalColors)
        editor.present(from: window) { [weak self] settings in
            self?.applyColorSettings(settings)
        }
    }

    private func applyColorSettings(_ settings: TerminalColorSettings) {
        guard settings != terminalColors, settings.scheme.isValid else { return }
        let previous = terminalColors.scheme
        terminalColors = settings
        settings.save(to: colorDefaults)
        let scheme = settings.scheme
        guard scheme != previous else { return }
        HarfPalette.apply(scheme)
        window?.backgroundColor = scheme.background.nativeColor
        window?.contentView?.layer?.backgroundColor = HarfPalette.canvas.cgColor
        singleTabTitle.textColor = HarfPalette.muted
        tabStrip.layer?.backgroundColor = HarfPalette.chrome.cgColor
        titleDivider.layer?.backgroundColor = HarfPalette.stroke.cgColor
        for tab in tabs {
            tab.updatePaneHeaders()
            updateTabButton(tab)
        }
        for tab in tabs {
            for pane in tab.panes { scheme.apply(to: pane) }
        }
    }

    @objc private func showOptions(_ sender: NSButton) {
        let menu = NSMenu()
        addItem("Color Schemes…", to: menu, action: #selector(showColorSchemes(_:)))
        menu.addItem(.separator())
        addItem("Metal Renderer (Experimental)", to: menu, action: #selector(toggleMetal(_:)))
        addItem("Background Notifications", to: menu, action: #selector(toggleNotifications(_:)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY), in: sender)
    }

    @objc private func selectTabByPosition(_ sender: NSMenuItem) {
        let index = sender.tag - 1
        guard tabs.count > 1, tabs.indices.contains(index) else { return }
        selectTab(tabs[index])
    }

    @objc private func nextTab(_ sender: Any?) { cycleTab(by: 1) }
    @objc private func previousTab(_ sender: Any?) { cycleTab(by: -1) }

    private func cycleTab(by offset: Int) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === selectedTab }) else { return }
        selectTab(tabs[(index + tabs.count + offset) % tabs.count])
    }

    @objc private func toggleMetal(_ sender: Any?) {
        guard let tab = selectedTab else { return }
        metalEnabled.toggle()
        applyRenderer(to: tab)
    }

    private func applyRenderer(to tab: TerminalTab) {
        do {
            for pane in tab.panes where pane.isUsingMetalRenderer != metalEnabled {
                try pane.setUseMetal(metalEnabled)
            }
        } catch {
            metalEnabled = false
            for pane in tab.panes where pane.isUsingMetalRenderer {
                try? pane.setUseMetal(false)
            }
            showMessage("Could not change the renderer", detail: error.localizedDescription)
        }
    }

    @objc private func toggleNotifications(_ sender: Any?) {
        guard !changingNotificationPermission else { return }
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else {
            showMessage("Open Harf.app to enable notifications", detail: "Build the app bundle with Scripts/build-app.sh.")
            return
        }
        changingNotificationPermission = true
        let requested = !notifications.enabled
        Task {
            defer { changingNotificationPermission = false }
            do {
                let enabled = try await notifications.setEnabled(requested)
                if requested, !enabled {
                    showMessage("Notifications are disabled", detail: "Allow notifications for Harf in System Settings.")
                }
            } catch {
                showMessage("Notifications are unavailable", detail: error.localizedDescription)
            }
        }
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        if let release = updater.available {
            confirmUpdate(release)
        } else {
            Task { await updater.check(userInitiated: true) }
        }
    }

    @objc private func toggleAutomaticUpdates(_ sender: Any?) {
        let enabled = !UserDefaults.standard.bool(forKey: HarfUpdater.automaticChecksPreference)
        UserDefaults.standard.set(enabled, forKey: HarfUpdater.automaticChecksPreference)
        if enabled { updater.startAutomaticChecks() } else { updater.stopAutomaticChecks() }
        automaticUpdatesMenuItem?.state = enabled ? .on : .off
    }

    private func refreshUpdateMenu() {
        guard let updateMenuItem else { return }
        if updater.isChecking {
            updateMenuItem.title = "Checking for Updates…"
            updateMenuItem.isEnabled = false
        } else if updater.isInstalling {
            updateMenuItem.title = "Installing Update…"
            updateMenuItem.isEnabled = false
        } else if let release = updater.available {
            updateMenuItem.title = "Update Harf to \(release.version)…"
            updateMenuItem.isEnabled = true
        } else {
            updateMenuItem.title = "Check for Updates…"
            updateMenuItem.isEnabled = true
        }
    }

    private func confirmUpdate(_ release: HarfUpdater.Release) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Harf \(release.version) is available"
        alert.informativeText = "You have version \(HarfUpdater.currentVersion). Harf will quit and reopen to finish updating."
        alert.addButton(withTitle: "Update Now")
        alert.addButton(withTitle: "Later")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            Task { await self.updater.install(release) }
        }
    }

    private func showMessage(_ title: String, detail: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.beginSheetModal(for: window)
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        let reason = exitCode.map { "Shell exited (\($0))" } ?? "Shell ended"
        source.feed(text: "\r\n[\(reason)]\r\n")
        if let tab = tabs.first(where: { $0.focusedPane === source }) {
            tab.sessionTitle = nil
            refreshTabButtons()
        }
    }

    func notificationPosted(source: LocalProcessTerminalView, title: String, body: String) {
        guard notifications.enabled, let tab = backgroundTab(containing: source) else { return }
        notifications.post(title: title, body: body, tabNumber: tab.number)
    }

    func bellRang(source: LocalProcessTerminalView, style: BellStyle) {
        if notifications.enabled, let tab = backgroundTab(containing: source) {
            notifications.post(title: "", body: "Terminal bell", tabNumber: tab.number)
        } else if style.playsSound {
            source.playDefaultBell()
        }
    }

    private func backgroundTab(containing source: TerminalView) -> TerminalTab? {
        guard let tab = tabs.first(where: { $0.panes.contains { $0 === source } }),
              tab !== selectedTab || !NSApp.isActive || window?.isKeyWindow != true else { return nil }
        return tab
    }

    @objc private func find(_ sender: NSMenuItem) {
        guard let tab = selectedTab, let pane = tab.focusedPane,
              let action = NSTextFinder.Action(rawValue: sender.tag) else { return }
        tab.lastFocusedPane = pane
        pane.runFindAction(action)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(splitRight(_:)), #selector(splitDown(_:)):
            return canSplit
        case #selector(togglePaneZoom(_:)):
            menuItem.title = selectedTab?.isZoomed == true ? "Restore Panes" : "Zoom Pane"
            return (selectedTab?.panes.count ?? 0) > 1
        case #selector(focusOtherPane(_:)):
            return (selectedTab?.panes.count ?? 0) > 1
        case #selector(nextTab(_:)), #selector(previousTab(_:)):
            return tabs.count > 1
        case #selector(selectTabByPosition(_:)):
            return tabs.count > 1 && tabs.indices.contains(menuItem.tag - 1)
        case #selector(toggleMetal(_:)):
            menuItem.state = metalEnabled ? .on : .off
            return selectedTab != nil
        case #selector(toggleNotifications(_:)):
            menuItem.state = notifications.enabled ? .on : .off
            return !changingNotificationPermission
        case #selector(toggleAutomaticUpdates(_:)):
            menuItem.state = UserDefaults.standard.bool(forKey: HarfUpdater.automaticChecksPreference) ? .on : .off
            return true
        case #selector(checkForUpdates(_:)):
            return !updater.isChecking && !updater.isInstalling
        case #selector(find(_:)):
            return selectedTab?.focusedPane != nil
        default:
            return true
        }
    }

    private func installMenu() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            bar.addItem(item)
            item.submenu = menu
            return menu
        }

        let app = menu("Harf")
        addItem("Color Schemes…", to: app, action: #selector(showColorSchemes(_:)), key: ",")
        app.addItem(.separator())
        updateMenuItem = addItem("Check for Updates…", to: app, action: #selector(checkForUpdates(_:)))
        automaticUpdatesMenuItem = addItem("Automatically Check for Updates", to: app,
                                           action: #selector(toggleAutomaticUpdates(_:)))
        automaticUpdatesMenuItem?.state = UserDefaults.standard.bool(forKey: HarfUpdater.automaticChecksPreference) ? .on : .off
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Harf", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = menu("File")
        addItem("New Tab", to: file, action: #selector(addTab(_:)), key: "t")
        addItem("Close Pane or Tab", to: file, action: #selector(closePaneOrTab(_:)), key: "w")
        addItem("Close Tab", to: file, action: #selector(closeTab(_:)), key: "w", modifiers: [.command, .shift])

        let edit = menu("Edit")
        edit.addItem(withTitle: "Copy", action: #selector(TerminalView.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(TerminalView.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        addItem("Find…", to: edit, action: #selector(find(_:)), key: "f").tag = NSTextFinder.Action.showFindInterface.rawValue
        addItem("Find Next", to: edit, action: #selector(find(_:)), key: "g").tag = NSTextFinder.Action.nextMatch.rawValue
        addItem("Find Previous", to: edit, action: #selector(find(_:)), key: "g", modifiers: [.command, .shift]).tag = NSTextFinder.Action.previousMatch.rawValue

        let terminal = menu("Terminal")
        addItem("Next Tab", to: terminal, action: #selector(nextTab(_:)), key: "\t", modifiers: .control)
        addItem("Previous Tab", to: terminal, action: #selector(previousTab(_:)), key: "\t", modifiers: [.control, .shift])
        let numberedItem = NSMenuItem(title: "Select Tab", action: nil, keyEquivalent: "")
        let numberedTabs = NSMenu(title: "Select Tab")
        numberedItem.submenu = numberedTabs
        terminal.addItem(numberedItem)
        for position in 1...9 {
            addItem("Tab \(position)", to: numberedTabs, action: #selector(selectTabByPosition(_:)),
                    key: String(position)).tag = position
        }
        terminal.addItem(.separator())
        addItem("Focus Next Pane", to: terminal, action: #selector(focusOtherPane(_:)), key: "\u{F703}", modifiers: [.command, .option])
        addItem("Zoom Pane", to: terminal, action: #selector(togglePaneZoom(_:)), key: "\r", modifiers: [.command, .shift])
        terminal.addItem(.separator())
        addItem("Metal Renderer (Experimental)", to: terminal, action: #selector(toggleMetal(_:)))
        addItem("Background Notifications", to: terminal, action: #selector(toggleNotifications(_:)))
        NSApp.mainMenu = bar
    }

    @discardableResult
    private func addItem(_ title: String, to menu: NSMenu, action: Selector, key: String = "",
                         modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
