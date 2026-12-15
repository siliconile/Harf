import AppKit
import SwiftTerm

@MainActor
final class HarfAppDelegate: NSObject, NSApplicationDelegate {
    // Back to front. The most recently focused window owns the main menu.
    fileprivate var nextTabNumber = 1
    private(set) var windows: [HarfWindowController] = []
    private(set) weak var quickWindow: HarfWindowController?
    private var previousApp: NSRunningApplication?
    private let hotKey = QuickHotKey()
    private var pendingOpenDirectories: [String] = []
    fileprivate let notifications = HarfNotifications()
    fileprivate var changingNotificationPermission = false
    fileprivate let updater = HarfUpdater()
    fileprivate let inheritedEnvironment: [String: String]
    fileprivate let defaults: UserDefaults
    fileprivate let configurationURL: URL?
    private(set) var configuration = HarfConfiguration()
    private var configurationWatcher: ConfigurationWatcher?
    private var reloadAfterSettings = false
    private(set) var configurationError: String? {
        didSet {
            if configurationError != oldValue { windows.forEach { $0.updateTitleRefresh() } }
        }
    }
    fileprivate var liveReload: Bool { defaults.object(forKey: "liveConfigReload") as? Bool ?? true }
    fileprivate let runCloseAlert: (NSAlert) -> NSApplication.ModalResponse
    fileprivate weak var settingsPanel: TerminalSettingsPanel?
    fileprivate var updateMenuItem: NSMenuItem?
    fileprivate var automaticUpdatesMenuItem: NSMenuItem?
    lazy var workspaces = WorkspaceMenu(defaults: defaults, capture: { [weak self] all in
        guard let self else { return [] }
        return self.captureWorkspace(all: all, includeQuick: self.quickWindow?.window?.isVisible == true)
    }, open: { [weak self] sessions in
        for session in sessions { self?.openWindow(session: session) }
    })
    fileprivate var menuActions: [NSMenuItem] = []

    var tabs: [TerminalTab] { windows.last?.tabs ?? [] }
    var selectedTab: TerminalTab? { windows.last?.selectedTab }
    func addTab(_ sender: Any?) { windows.last?.addTab(sender) }

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         defaults: UserDefaults = .standard,
         configurationURL: URL? = nil,
         runCloseAlert: @escaping (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
        inheritedEnvironment = environment
        self.defaults = defaults
        self.configurationURL = configurationURL
        self.runCloseAlert = runCloseAlert
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        startConfigurationWatcher()
        var failure: Error?
        do { try reloadConfiguration() } catch { failure = error }
        updater.onStateChange = { [weak self] in self?.windows.last?.refreshUpdateMenu() }
        updater.confirmRelaunch = { [weak self] in self?.confirmUpdateRelaunch() == true }
        updater.startAutomaticChecks()
        notifications.restorePresentationDelegate()
        HarfPalette.apply(TerminalColorSettings.load(from: defaults).scheme)
        let sessions = WorkspaceSession.loadAll(from: defaults)
        for session in sessions.dropLast() { openWindow(session: session) }
        openWindow(session: sessions.last, directories: pendingOpenDirectories)
        pendingOpenDirectories.removeAll()
        NSApp.activate()
        if NSApp.delegate === self { setQuickShortcut(QuickShortcut.load(from: defaults)) }
        if let failure { windows.last?.showConfigurationError(failure) }
    }

    private func startConfigurationWatcher() {
        guard liveReload, let configurationURL else { return }
        configurationWatcher = ConfigurationWatcher(url: configurationURL) { [weak self] result in
            guard let self else { return }
            if self.settingsPanel?.sheetParent != nil {
                self.reloadAfterSettings = true
                return
            }
            // A failed save should never open a sheet over the user's terminal.
            try? self.installConfiguration(onlyChanges: true) { try HarfConfiguration.parse(result.get()) }
        }
    }

    fileprivate func toggleLiveReload() {
        let enabled = !liveReload
        defaults.set(enabled, forKey: "liveConfigReload")
        if enabled {
            startConfigurationWatcher()
            configurationWatcher?.schedule()
        } else {
            configurationWatcher = nil
            reloadAfterSettings = false
        }
    }

    fileprivate func settingsDidClose() {
        if reloadAfterSettings {
            reloadAfterSettings = false
            configurationWatcher?.schedule()
        }
    }

    func reloadConfiguration() throws {
        guard let configurationURL else { return }
        configurationWatcher?.cancelPending()
        try installConfiguration { try HarfConfiguration.read(at: configurationURL) }
    }

    private func installConfiguration(onlyChanges: Bool = false, _ load: () throws -> HarfConfiguration) throws {
        do {
            let next = try load()
            configurationError = nil
            if onlyChanges && next == configuration { return }
            configuration = next
            windows.last?.applyConfiguration(next)
        } catch {
            configurationError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            throw error
        }
    }

    fileprivate func setQuickShortcut(_ shortcut: QuickShortcut) {
        guard hotKey.register(shortcut) else {
            let alert = NSAlert()
            alert.messageText = "Quick Terminal shortcut unavailable"
            alert.informativeText = "Couldn’t register \(shortcut.label). Choose another shortcut in Settings → General. Quick Terminal is still available in View."
            if let window = windows.last?.window { alert.beginSheetModal(for: window) }
            return
        }
        if shortcut != QuickShortcut.load(from: defaults) {
            defaults.set(shortcut.rawValue, forKey: QuickShortcut.key)
        }
    }

    @objc func toggleQuickTerminal() {
        guard NSApp.modalWindow == nil else { return }
        if let quickWindow, let window = quickWindow.window, window.isVisible,
           !window.isMiniaturized, !NSApp.isHidden {
            guard window.attachedSheet == nil else { window.attachedSheet?.makeKey(); return }
            window.orderOut(nil)
            quickWindow.updateTitleRefresh()
            if let normal = windows.last(where: { $0 !== quickWindow }) { focus(normal) }
            returnToPreviousApp()
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front == NSRunningApplication.current ? nil : front
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if let quickWindow, let window = quickWindow.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            QuickTerminal.position(window)
            window.makeKeyAndOrderFront(nil)
            focus(quickWindow)
            quickWindow.updateTitleRefresh()
        } else {
            openWindow(quick: true)
        }
        NSApp.activate()
        if let content = quickWindow?.window?.contentView, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let slide = CABasicAnimation(keyPath: "position.y")
            slide.isAdditive = true
            slide.fromValue = content.bounds.height
            slide.toValue = 0
            slide.duration = 0.16
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            content.layer?.add(slide, forKey: "quickTerminal")
        }
    }

    private func returnToPreviousApp() {
        defer { previousApp = nil }
        guard NSApp.isActive, let previousApp, !previousApp.isTerminated else { return }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let quickWindow, quickWindow.window?.isVisible == false {
            toggleQuickTerminal()
            return false
        }
        return true
    }

    fileprivate func openWindow(session: WorkspaceSession? = nil, directories: [String] = [], directory: String? = nil,
                                moving tab: TerminalTab? = nil, at point: NSPoint? = nil, quick: Bool = false) {
        let controller = HarfWindowController(app: self)
        if quick { quickWindow = controller }
        let previous = windows.last
        windows.append(controller)
        if previous == nil { controller.installMenu() }
        else { routeMenu(to: controller) }
        controller.show(session: session, directories: directories, directory: directory,
                        cascadeFrom: session == nil && !quick ? previous?.window : nil, moving: tab, at: point)
    }

    private func routeMenu(to controller: HarfWindowController) {
        for item in menuActions { item.target = controller }
    }

    fileprivate func focus(_ controller: HarfWindowController) {
        guard windows.last !== controller, let index = windows.firstIndex(where: { $0 === controller }) else { return }
        routeMenu(to: controller)
        windows.remove(at: index)
        windows.append(controller)
    }

    fileprivate func close(_ controller: HarfWindowController) {
        guard let index = windows.firstIndex(where: { $0 === controller }) else { return }
        if controller === quickWindow {
            quickWindow = nil
            if !controller.tabs.isEmpty { returnToPreviousApp() }
            previousApp = nil
        } else if !windows.contains(where: { $0 !== controller && $0 !== quickWindow }) {
            saveWorkspace()
        }
        let active = windows.last === controller
        windows.remove(at: index)
        if active, let next = windows.last { routeMenu(to: next) }
        controller.shutdown()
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
        guard let current = windows.last(where: { $0 !== quickWindow }), let window = current.window else {
            if quickWindow != nil {
                openWindow(directories: directories)
                application.activate()
                return
            }
            pendingOpenDirectories.append(contentsOf: directories)
            return
        }
        for directory in directories { current.addTab(in: directory) }
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        application.activate()
    }

    private func confirmQuit(_ action: String) -> Bool {
        guard let current = windows.last else { return true }
        return current.confirmClosing(windows.flatMap { $0.tabs.flatMap(\.panes) }, action: action)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        updater.isRelaunching || confirmQuit("Quit Harf") ? .terminateNow : .terminateCancel
    }

    func confirmUpdateRelaunch() -> Bool { confirmQuit("Quit and Update") }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { quickWindow == nil }

    private func captureWorkspace(all: Bool, includeQuick: Bool = false) -> [WorkspaceSession] {
        let eligible = includeQuick ? windows : windows.filter { $0 !== quickWindow }
        let sources = eligible.suffix(all ? eligible.count : 1)
        let sessions = sources.compactMap { $0.snapshot() }
        return sessions.count == sources.count ? sessions : []
    }

    private func saveWorkspace() {
        guard WorkspaceSession.enabled(in: defaults), !windows.isEmpty else { return }
        let sessions = captureWorkspace(all: true)
        guard !sessions.isEmpty, let data = try? JSONEncoder().encode(sessions) else { return }
        defaults.set(data, forKey: WorkspaceSession.key)
    }

    func applicationWillTerminate(_ notification: Notification) {
        configurationWatcher = nil
        hotKey.stop()
        updater.stopAutomaticChecks()
        saveWorkspace()
        for controller in windows {
            controller.shutdown()
            controller.window?.orderOut(nil)
        }
        windows.removeAll()
    }

    func applicationDidHide(_ notification: Notification) { windows.forEach { $0.updateTitleRefresh() } }
    func applicationDidUnhide(_ notification: Notification) { windows.forEach { $0.updateTitleRefresh() } }
}

@MainActor
final class HarfWindowController: NSObject, NSWindowDelegate, LocalProcessTerminalViewDelegate, NSMenuItemValidation {
    fileprivate(set) var window: NSWindow?
    private var blurView: NSVisualEffectView?
    private var backgroundOpacity: CGFloat = 1
    private var frameBeforeFullScreen: NSRect?
    private let terminalContainer = NSView()
    private var insets: [NSLayoutConstraint] = []
    private let tabStrip = HarfTabStrip()
    private let titleDivider = NSView()
    private var newTabButton: NSButton?
    private var tabViewportWidth: NSLayoutConstraint?
    private var statusAfterTabs: NSLayoutConstraint?
    private(set) var sessionStatus = NSTextField(labelWithString: "Harf")
    private let tabScroll = NSScrollView()
    private let tabButtons = NSStackView()
    private var tabChips: [Int: HarfTabChip] = [:]
    private var titleRefresh: Task<Void, Never>?
    private var updatingTitles = false
    private(set) var tabs: [TerminalTab] = []
    private(set) var selectedTab: TerminalTab?
    private var shortcuts: KeyboardShortcuts
    private weak var findButton: NSButton?
    private var preferences: TerminalPreferences
    private var fonts: TerminalFonts
    private var zoom = 0
    private var displayedFonts: TerminalFonts {
        var result = fonts
        result.size += zoom
        return result
    }
    private var terminalColors: TerminalColorSettings

    private unowned let app: HarfAppDelegate
    private var inheritedEnvironment: [String: String] { app.inheritedEnvironment }
    private var defaults: UserDefaults { app.defaults }
    private var notifications: HarfNotifications { app.notifications }
    private var updater: HarfUpdater { app.updater }

    fileprivate init(app: HarfAppDelegate) {
        self.app = app
        shortcuts = KeyboardShortcuts.load(from: app.defaults)
        preferences = app.configuration.preferences(over: TerminalPreferences.load(from: app.defaults))
        fonts = app.configuration.fonts(over: TerminalFonts.load(from: app.defaults))
        terminalColors = TerminalColorSettings.load(from: app.defaults)
        zoom = app.windows.last?.zoom ?? 0
    }

    fileprivate func show(session: WorkspaceSession?, directories: [String], directory: String?, cascadeFrom: NSWindow?, moving tab: TerminalTab?, at point: NSPoint?) {
        createWindow(session: session)
        if let cascadeFrom, let window {
            let frame = cascadeFrom.frame
            window.cascadeTopLeft(from: NSPoint(x: frame.minX + 22, y: frame.maxY - 22))
        }
        if let tab {
            if let point, let window, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
                var frame = window.frame
                frame.origin = NSPoint(x: point.x - frame.width / 2, y: point.y - frame.height + 18)
                window.setFrame(window.constrainFrameRect(frame, to: screen), display: false)
            }
            receive(tab, at: 0)
        }
        if let session {
            for saved in session.tabs {
                let tab = createTab()
                tab.customTitle = saved.title
                tab.sessionTitle = saved.directories[saved.focused]
                tab.pendingSession = saved
            }
            if directories.isEmpty { selectTab(tabs[session.selected]) }
        }
        if directories.isEmpty && tabs.isEmpty {
            addTab(in: directory)
        } else {
            for directory in directories { addTab(in: directory) }
        }
        window?.makeKeyAndOrderFront(nil)
        updateTitleRefresh()
    }

    @objc private func newWindow(_ sender: Any?) {
        let path = selectedTab?.focusedPane.flatMap { TerminalSessionTitle.workingDirectory(shellPID: $0.process.shellPid) }
        app.openWindow(directory: path)
    }

    func windowDidBecomeKey(_ notification: Notification) { app.focus(self) }
    func windowDidBecomeMain(_ notification: Notification) { app.focus(self) }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmClosing(tabs.flatMap(\.panes), action: "Close Window")
    }
    func windowWillClose(_ notification: Notification) { app.close(self) }

    fileprivate func snapshot() -> WorkspaceSession? {
        guard let selected = tabs.firstIndex(where: { $0 === selectedTab }) else { return nil }
        return WorkspaceSession(selected: selected, tabs: tabs.map { $0.snapshot() },
                                windowFrame: frameBeforeFullScreen ?? window?.frame)
    }

    fileprivate func shutdown() {
        tabStrip.cancelDrag()
        window?.delegate = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        titleRefresh?.cancel()
        titleRefresh = nil
        for tab in tabs { tab.close() }
    }

    func windowDidMiniaturize(_ notification: Notification) { updateTitleRefresh() }
    func windowDidDeminiaturize(_ notification: Notification) { updateTitleRefresh() }

    func windowWillEnterFullScreen(_ notification: Notification) { frameBeforeFullScreen = window?.frame }
    func windowDidExitFullScreen(_ notification: Notification) { frameBeforeFullScreen = nil }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { frameBeforeFullScreen = nil }

    private func createWindow(session: WorkspaceSession?) {
        let frame = NSRect(x: 0, y: 0, width: 840, height: 520)
        let window = HarfWindow(contentRect: frame, styleMask: [
            .titled, .closable, .miniaturizable, .resizable, .fullSizeContentView
        ], backing: .buffered, defer: false)
        window.tabbingMode = .disallowed
        window.title = "Harf"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 555, height: 250)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.shortcuts = shortcuts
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
        let strip = tabStrip
        window.tabStrip = strip
        strip.onNewTab = { [weak self] in self?.addTab(nil) }
        strip.onTabDrag = { [weak self] number, point, finished in
            self?.dragTab(number, to: point, finished: finished)
        }
        strip.onCancelDrag = { [weak self] in self?.dropMarker.removeFromSuperview() }
        strip.wantsLayer = true
        strip.layer?.backgroundColor = HarfPalette.chrome.cgColor
        let divider = titleDivider
        divider.wantsLayer = true
        divider.layer?.backgroundColor = HarfPalette.stroke.cgColor

        let newTab = chromeButton("plus", label: "New Tab", target: self, action: #selector(addTab(_:)))
        newTabButton = newTab
        let search = chromeButton("magnifyingglass", label: "Find", target: self, action: #selector(showFind(_:)))
        findButton = search
        updateShortcutLabels()
        let options = chromeButton("gearshape", label: "Terminal Options", target: self, action: #selector(showOptions(_:)))
        strip.titleButtons = [newTab, search, options]
        strip.tabScroll = tabScroll
        let tools = NSStackView(views: [search, options])
        tools.orientation = .horizontal
        tools.alignment = .centerY
        tools.spacing = 6
        sessionStatus.setContentCompressionResistancePriority(.init(760), for: .horizontal)
        let centeredStatus = sessionStatus.centerXAnchor.constraint(equalTo: strip.centerXAnchor)
        centeredStatus.priority = .defaultLow
        statusAfterTabs = sessionStatus.leadingAnchor.constraint(greaterThanOrEqualTo: newTab.trailingAnchor, constant: 6)
        sessionStatus.lineBreakMode = .byTruncatingTail
        sessionStatus.font = .systemFont(ofSize: 12, weight: .semibold)
        sessionStatus.textColor = HarfPalette.muted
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
        for view in [tabScroll, newTab, tools, sessionStatus] {
            view.translatesAutoresizingMaskIntoConstraints = false
            strip.addSubview(view)
        }
        tabScroll.isHidden = true
        newTab.isHidden = true
        let viewportWidth = tabScroll.widthAnchor.constraint(equalToConstant: 0)
        viewportWidth.priority = .defaultHigh
        tabViewportWidth = viewportWidth
        insets = [
            terminalContainer.topAnchor.constraint(equalTo: divider.bottomAnchor),
            terminalContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: terminalContainer.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: terminalContainer.bottomAnchor)
        ]
        for constraint in insets { constraint.constant = app.configuration.padding }
        NSLayoutConstraint.activate(insets + [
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
            sessionStatus.trailingAnchor.constraint(lessThanOrEqualTo: tools.leadingAnchor, constant: -6),
            centeredStatus,
            sessionStatus.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            divider.topAnchor.constraint(equalTo: strip.bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            divider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])

        window.contentView = content
        let minimumContent = NSRect(origin: .zero, size: window.contentMinSize)
        let minimumFrame = window.frameRect(forContentRect: minimumContent).size
        if app.quickWindow === self {
            window.title = "Quick Terminal"
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            QuickTerminal.position(window)
        } else if let restored = session?.restoredFrame(on: NSScreen.screens.map(\.visibleFrame), minimum: minimumFrame) {
            window.setFrame(restored, display: false)
        } else {
            window.center()
        }
        content.layoutSubtreeIfNeeded()
        self.window = window
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayAccessibilityChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateBackground()
    }

    @objc private func displayAccessibilityChanged(_ notification: Notification) {
        updateBackground()
    }

    private func updateBackground() {
        guard let window, let content = window.contentView else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        backgroundOpacity = reduce ? 1 : CGFloat(preferences.opacity) / 100
        let opaque = backgroundOpacity == 1
        window.isOpaque = opaque
        window.backgroundColor = opaque ? HarfPalette.chrome : .clear
        content.layer?.backgroundColor = opaque ? HarfPalette.canvas.cgColor : nil

        if preferences.blur && !opaque {
            if blurView == nil {
                let effect = NSVisualEffectView()
                effect.blendingMode = .behindWindow
                effect.material = .underWindowBackground
                effect.state = .active
                effect.translatesAutoresizingMaskIntoConstraints = false
                content.addSubview(effect, positioned: .below, relativeTo: terminalContainer)
                NSLayoutConstraint.activate([
                    effect.leadingAnchor.constraint(equalTo: terminalContainer.leadingAnchor),
                    effect.trailingAnchor.constraint(equalTo: terminalContainer.trailingAnchor),
                    effect.topAnchor.constraint(equalTo: terminalContainer.topAnchor),
                    effect.bottomAnchor.constraint(equalTo: terminalContainer.bottomAnchor)
                ])
                blurView = effect
            }
        } else {
            blurView?.removeFromSuperview()
            blurView = nil
        }
        for tab in tabs {
            for pane in tab.panes where pane.backgroundOpacity != backgroundOpacity {
                pane.backgroundOpacity = backgroundOpacity
                pane.marks.needsDisplay = true
            }
        }
    }

    @objc func addTab(_ sender: Any?) {
        if self === app.quickWindow, window?.isVisible == false { app.toggleQuickTerminal() }
        let directory = selectedTab?.focusedPane.flatMap { TerminalSessionTitle.workingDirectory(shellPID: $0.process.shellPid) }
        addTab(in: directory)
    }

    fileprivate func addTab(in directory: String?) {
        let tab = createTab()
        selectTab(tab)
        startPane(in: tab, directory: directory)
    }

    private func createTab() -> TerminalTab {
        let tab = TerminalTab(number: app.nextTabNumber)
        app.nextTabNumber += 1
        insert(tab, at: tabs.count)
        return tab
    }

    private func insert(_ tab: TerminalTab, at index: Int) {
        tabs.insert(tab, at: index)
        let chip = HarfTabChip(number: tab.number, target: self,
                               select: #selector(selectTabButton(_:)), close: #selector(closeTabButton(_:)))
        let menu = NSMenu()
        addItem("Rename Tab…", to: menu, action: #selector(renameTab(_:))).tag = tab.number
        addItem("Move Tab to New Window", to: menu, action: #selector(detachTab(_:))).tag = tab.number
        addItem("Close Tab", to: menu, action: #selector(closeTabButton(_:))).tag = tab.number
        chip.menu = menu
        chip.selectButton.menu = menu
        chip.closeButton.menu = menu
        tabChips[tab.number] = chip
        tabButtons.insertArrangedSubview(chip, at: index)
    }

    private lazy var dropMarker: NSView = {
        let marker = NSView()
        marker.wantsLayer = true
        marker.layer?.backgroundColor = HarfPalette.accent.cgColor
        return marker
    }()

    private func dragTab(_ number: Int, to point: NSPoint, finished: Bool) {
        guard let from = tabs.firstIndex(where: { $0.number == number }), window?.attachedSheet == nil else { return }
        let tab = tabs[from]
        guard let target = app.windows.reversed().first(where: {
            guard let window = $0.window else { return false }
            return window.isVisible && window.isOnActiveSpace && !window.isMiniaturized && window.frame.contains(point)
        }), let targetWindow = target.window else {
            dropMarker.removeFromSuperview()
            if finished, tabs.count > 1 {
                extract(tab, at: from)
                app.openWindow(moving: tab, at: point)
            }
            return
        }
        let strip = target.tabStrip
        let local = strip.convert(targetWindow.convertPoint(fromScreen: point), from: nil)
        guard targetWindow.attachedSheet == nil, strip.bounds.contains(local),
              local.x >= HarfTabStrip.windowControlsWidth else {
            dropMarker.removeFromSuperview()
            return
        }
        let buttons = target.tabButtons
        let x = buttons.convert(local, from: strip).x
        let chips = buttons.arrangedSubviews
        let slot = target.tabs.count == 1 ? 1 : chips.firstIndex { x < $0.frame.midX } ?? chips.count
        if !finished {
            let edge = slot < chips.count ? chips[slot].frame.minX - 3 : buttons.bounds.maxX
            let markerX = target.tabs.count == 1 ? local.x : buttons.convert(NSPoint(x: edge, y: 0), to: strip).x
            if dropMarker.superview !== strip {
                dropMarker.removeFromSuperview()
                strip.addSubview(dropMarker)
            }
            let right = target.tabs.count == 1 ? strip.bounds.maxX : target.tabScroll.frame.maxX
            let position = max(HarfTabStrip.windowControlsWidth, min(markerX, right - 3))
            let frame = NSRect(x: position.rounded(), y: 5, width: 3, height: strip.bounds.height - 10)
            if dropMarker.frame != frame { dropMarker.frame = frame }
            return
        }
        if target === self {
            let to = slot > from ? slot - 1 : slot
            guard from != to, let chip = tabChips[number] else { return }
            tabs.remove(at: from)
            tabs.insert(tab, at: to)
            buttons.removeArrangedSubview(chip)
            chip.removeFromSuperview()
            buttons.insertArrangedSubview(chip, at: to)
            refreshTabButtons()
            _ = buttons.scrollToVisible(chip.frame)
        } else {
            extract(tab, at: from)
            target.receive(tab, at: slot)
            targetWindow.makeKeyAndOrderFront(nil)
            app.focus(target)
            if tabs.isEmpty { window?.close() }
        }
    }

    private func receive(_ tab: TerminalTab, at index: Int) {
        insert(tab, at: index)
        for pane in tab.panes { bind(pane, to: tab) }
        selectTab(tab)
    }

    @objc private func detachTab(_ sender: NSMenuItem) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.number == sender.tag }) else { return }
        let tab = tabs[index]
        extract(tab, at: index)
        app.openWindow(moving: tab)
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
        if let saved = tab.pendingSession {
            tab.pendingSession = nil
            _ = appendPane(in: tab)
            if let root = saved.root {
                _ = appendPane(in: tab, after: tab.panes[0], sideBySide: root.vertical)
            }
            if let branch = saved.branch, let index = saved.branchIndex {
                _ = appendPane(in: tab, after: tab.panes[index], sideBySide: branch.vertical)
            }
            tab.restoreLayout(saved)
            for (index, pane) in tab.panes.enumerated() {
                launchShell(in: pane, directory: saved.directory(at: index))
            }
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
        statusAfterTabs?.isActive = visible
        updateTitleRefresh()
        for (index, tab) in tabs.enumerated() { updateTabButton(tab, position: index + 1) }
        layoutTabButtons()
    }

    private func layoutTabButtons() {
        tabButtons.layoutSubtreeIfNeeded()
        let width = tabButtons.fittingSize.width
        tabButtons.setFrameSize(NSSize(width: width, height: 34))
        tabViewportWidth?.constant = width
        tabStrip.layoutSubtreeIfNeeded()
    }

    private func updateTabButton(_ tab: TerminalTab, position: Int) {
        guard let chip = tabChips[tab.number] else { return }
        chip.update(title: tab.title, position: position, selected: tab === selectedTab, unread: tab.hasUnreadOutput)
        updateTabTooltip(tab, position: position)
    }

    private func updateTabTooltip(_ tab: TerminalTab, position: Int) {
        guard let chip = tabChips[tab.number] else { return }
        chip.selectButton.toolTip = if position <= 9 {
            "\(tab.fullTitle) (⌘\(position))"
        } else {
            tab.fullTitle
        }
        if let summary = tab.focusedPane?.command.summary {
            chip.selectButton.toolTip = (chip.selectButton.toolTip ?? tab.fullTitle) + "\n" + summary
        }
    }

    private func refreshPaneControls() {
        selectedTab?.updatePaneHeaders()
    }

    fileprivate func updateTitleRefresh() {
        let summary = selectedTab?.focusedPane?.command.summary
        let warning = app.configurationError == nil ? "" : "⚠ harf.toml · "
        if sessionStatus.toolTip != app.configurationError { sessionStatus.toolTip = app.configurationError }
        let status = warning + (app.quickWindow === self ? "Quick Terminal" : "Harf") + (summary.map { " · " + $0 } ?? "")
        if sessionStatus.stringValue != status { sessionStatus.stringValue = status }
        // A shell at its prompt keeps its last locally verified title until the next command.
        var needsRefresh = false
        var changed = false
        if tabs.count > 1 {
            for (index, tab) in tabs.enumerated() {
                guard tab.customTitle == nil, let pane = tab.focusedPane, pane.process.running else { continue }
                guard let title = pane.idleTitle else {
                    needsRefresh = true
                    continue
                }
                if tab.sessionTitle != title {
                    tab.sessionTitle = title
                    updateTabButton(tab, position: index + 1)
                    changed = true
                }
            }
        }
        if changed { layoutTabButtons() }
        guard needsRefresh, let window, window.isVisible,
              !window.isMiniaturized, !NSApp.isHidden else {
            titleRefresh?.cancel()
            titleRefresh = nil
            return
        }
        guard titleRefresh == nil else { return }
        titleRefresh = Task { [weak self] in
            while !Task.isCancelled, self != nil {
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
        var generations: [Int32: Int] = [:]
        for tab in tabs {
            guard tab.customTitle == nil, let pane = tab.focusedPane, pane.process.running,
                  pane.idleTitle == nil, pane.process.shellPid > 0 else { continue }
            generations[pane.process.shellPid] = pane.titleGeneration
        }
        let pids = Array(generations.keys)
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
            for (index, tab) in tabs.enumerated() {
                guard tab.customTitle == nil, let pane = tab.focusedPane, pane.process.running,
                      generations[pane.process.shellPid] == pane.titleGeneration,
                      let title = titles[pane.process.shellPid] else { continue }
                if pane.command.atPrompt { pane.idleTitle = title }
                guard tab.sessionTitle != title else { continue }
                tab.sessionTitle = title
                updateTabButton(tab, position: index + 1)
                changed = true
            }
            if changed { layoutTabButtons() }
            updateTitleRefresh()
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
                    if let index = self.tabs.firstIndex(where: { $0 === tab }) {
                        self.updateTabButton(tab, position: index + 1)
                    }
                }
            }
        }
    }

    private func startPane(in tab: TerminalTab, after source: HarfTerminalView? = nil,
                           sideBySide: Bool = true, directory: String? = nil) {
        let pane = appendPane(in: tab, after: source, sideBySide: sideBySide)
        applyRenderer(to: tab)
        focus(pane, in: tab)
        launchShell(in: pane, directory: directory)
        updateTitleRefresh()
        updateSessionTitles()
    }

    private func appendPane(in tab: TerminalTab, after source: HarfTerminalView? = nil,
                            sideBySide: Bool = true) -> HarfTerminalView {
        let pane = makeTerminal(frame: tab.split.bounds, scheme: terminalColors.scheme, fonts: displayedFonts,
                                preferences: preferences, configuration: app.configuration)
        if backgroundOpacity < 1 { pane.backgroundOpacity = backgroundOpacity }
        pane.monitor.clearHistory(enabled: inheritedEnvironment["HARF_COMMAND_HISTORY"] != "0")
        _ = tab.append(pane, after: source, sideBySide: sideBySide)
        bind(pane, to: tab)
        return pane
    }

    private func bind(_ pane: HarfTerminalView, to tab: TerminalTab) {
        pane.processDelegate = self
        tab.frame(for: pane)?.onClose = { [weak self, weak pane] in
            if let pane { self?.closePane(pane) }
        }
        pane.onFocus = { [weak self, weak tab, weak pane] in
            guard let self, let tab, let pane, self.selectedTab === tab else { return }
            guard tab.lastFocusedPane !== pane else { return }
            tab.lastFocusedPane = pane
            if let index = self.tabs.firstIndex(where: { $0 === tab }) {
                self.updateTabTooltip(tab, position: index + 1)
            }
            tab.updatePaneHeaders()
            self.updateTitleRefresh()
            self.updateSessionTitles()
        }
        pane.onCommandChange = { [weak self, weak tab, weak pane] completion in
            guard let self, let tab, let pane else { return }
            if let completion, self.notifications.enabled,
               pane.isHiddenOrHasHiddenAncestor || self.backgroundTab(containing: pane) != nil,
               let index = tab.panes.firstIndex(where: { $0 === pane }),
               let summary = completion.summary {
                self.notifications.post(title: "Harf · Terminal \(tab.number) · Pane \(index + 1)",
                                        body: "Command finished · " + summary, tabNumber: tab.number)
            }
            if self.selectedTab === tab, tab.panes.count > 1 { tab.updatePaneHeaders() }
            guard tab.focusedPane === pane else { return }
            if self.tabs.count > 1, let index = self.tabs.firstIndex(where: { $0 === tab }) {
                self.updateTabTooltip(tab, position: index + 1)
            }
            self.updateTitleRefresh()
            self.updateSessionTitles()
        }
        pane.addWorkspaceMenuItems = { [weak self] menu in self?.addWorkspaceMenuItems(to: menu) }
    }

    private func launchShell(in pane: HarfTerminalView, directory: String?) {
        let inherited = inheritedEnvironment
        let preferredShell = inherited["SHELL"] ?? "/bin/zsh"
        let executable = preferredShell.hasPrefix("/") &&
            FileManager.default.isExecutableFile(atPath: preferredShell) ? preferredShell : "/bin/zsh"
        let launch = ShellLaunch(executable: executable, inherited: inherited)
        pane.startProcess(
            executable: executable,
            args: launch.arguments,
            environment: launch.environment,
            execName: "-" + URL(fileURLWithPath: executable).lastPathComponent,
            currentDirectory: directory ?? FileManager.default.homeDirectoryForCurrentUser.path
        )
    }

    private func focus(_ pane: HarfTerminalView?, in tab: TerminalTab) {
        guard let pane else { return }
        tab.lastFocusedPane = pane
        window?.makeFirstResponder(pane)
        if let index = tabs.firstIndex(where: { $0 === tab }) {
            updateTabTooltip(tab, position: index + 1)
        }
        updateTitleRefresh()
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

    fileprivate func confirmClosing(_ panes: [HarfTerminalView], action: String) -> Bool {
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
        return app.runCloseAlert(alert) == .alertSecondButtonReturn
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
            if let window, windowShouldClose(window) { window.close() }
            return
        }
        guard confirmClosing(tab.panes, action: "Close Tab") else { return }
        tab.close()
        extract(tab, at: index)
    }

    private func extract(_ tab: TerminalTab, at index: Int) {
        let wasSelected = selectedTab === tab
        if wasSelected {
            tab.lastFocusedPane = tab.focusedPane
            selectedTab = nil
            for pane in tab.panes { pane.runFindAction(.hideFindInterface) }
            tab.view.removeFromSuperview()
        }
        tabs.remove(at: index)
        if let chip = tabChips.removeValue(forKey: tab.number) {
            tabButtons.removeArrangedSubview(chip)
            chip.removeFromSuperview()
        }
        if tabs.isEmpty { return }
        if wasSelected {
            selectTab(tabs[min(index, tabs.count - 1)])
        } else {
            refreshTabButtons()
        }
    }

    private func addCommandItems(to menu: NSMenu) {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        addShortcut(.history, to: menu, action: #selector(showHistory(_:)))
        addShortcut(.previousCommand, to: menu, action: #selector(previousCommand(_:)))
        addShortcut(.nextCommand, to: menu, action: #selector(nextCommand(_:)))
        addShortcut(.copyOutput, to: menu, action: #selector(copyLatestOutput(_:)))
    }

    @objc private func toggleQuick(_ sender: Any?) { app.toggleQuickTerminal() }

    @objc private func showPalette(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, let menu = NSApp.mainMenu else { return }
        let extra = NSMenu()
        addShortcut(.splitRight, to: extra, action: #selector(splitRight(_:)))
        addShortcut(.splitBelow, to: extra, action: #selector(splitDown(_:)))
        if let tab = selectedTab {
            addItem("Rename Tab…", to: extra, action: #selector(renameTab(_:))).tag = tab.number
            if tabs.count > 1 {
                addItem("Move Tab to New Window", to: extra, action: #selector(detachTab(_:))).tag = tab.number
            }
        }
        let actions = (menu.items.compactMap(\.submenu) + [extra]).flatMap { $0.items }
        var items: [NSMenuItem] = []
        for entry in actions {
            for item in entry.submenu?.items ?? [entry] {
                guard !item.isHidden, item.action != nil, item.action != #selector(showPalette(_:)),
                      item.target === self || item.target === app.workspaces else { continue }
                // The main menu follows the key window. Freeze this sheet's target and tags.
                guard let copy = item.copy() as? NSMenuItem else { continue }
                if item.target === self {
                    guard validateMenuItem(copy) else { continue }
                    if item.action == #selector(selectTabByPosition(_:)) {
                        copy.title += " · " + tabs[item.tag - 1].title
                    }
                } else if let name = item.representedObject as? String {
                    copy.title = "Workspace · " + name + " · " + item.title
                } else {
                    copy.title = "Workspace · " + item.title
                }
                items.append(copy)
            }
        }
        CommandPalette(items: items).present(in: window)
    }

    @objc private func showHistory(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, let pane = selectedTab?.focusedPane else { return }
        CommandHistorySheet(pane: pane).present(in: window)
    }

    @objc private func previousCommand(_ sender: Any?) {
        if selectedTab?.focusedPane?.navigateCommand(previous: true) != true { NSSound.beep() }
    }

    @objc private func nextCommand(_ sender: Any?) {
        if selectedTab?.focusedPane?.navigateCommand(previous: false) != true { NSSound.beep() }
    }

    @objc private func copyLatestOutput(_ sender: Any?) {
        if selectedTab?.focusedPane?.copyLatestOutput() != true { NSSound.beep() }
    }

    private func addWorkspaceMenuItems(to menu: NSMenu) {
        if let find = menu.item(withTitle: "Find…") { shortcuts[.find].apply(to: find) }
        addCommandItems(to: menu)
        menu.addItem(.separator())
        addShortcut(.newTab, to: menu, action: #selector(addTab(_:)))
        addShortcut(.splitRight, to: menu, action: #selector(splitRight(_:)))
        addShortcut(.splitBelow, to: menu, action: #selector(splitDown(_:)))
        let zoomTitle = selectedTab?.isZoomed == true ? "Restore Panes" : "Zoom Pane"
        addShortcut(.zoomPane, to: menu, action: #selector(togglePaneZoom(_:)), title: zoomTitle)
        let closeTitle = (selectedTab?.panes.count ?? 0) > 1 ? "Close Pane" : "Close Tab"
        addShortcut(.closePane, to: menu, action: #selector(closeFocusedPane(_:)), title: closeTitle)
    }

    @objc private func showFind(_ sender: Any?) {
        selectedTab?.focusedPane?.runFindAction(.showFindInterface)
    }

    private func updateShortcutLabels() {
        for (button, action) in [(newTabButton, ShortcutAction.newTab), (findButton, .find)] {
            let label = "\(action.definition.title.replacingOccurrences(of: "…", with: "")) (\(shortcuts[action].label))"
            button?.toolTip = label
            button?.setAccessibilityLabel(label)
        }
    }

    @objc private func showShortcuts(_ sender: Any?) { presentSettings(.shortcuts) }
    @objc private func showSettings(_ sender: Any?) { presentSettings(.general) }

    private func presentSettings(_ section: TerminalSettingsPanel.Section) {
        if let existing = app.settingsPanel, let owner = existing.sheetParent {
            owner.makeKeyAndOrderFront(nil)
            existing.makeKey()
            return
        }
        guard let window, window.attachedSheet == nil else { return }
        let initial = TerminalSettingsPanel.Values(
            fonts: fonts, preferences: preferences, restoreSession: WorkspaceSession.enabled(in: defaults),
            notifications: notifications.enabled,
            updates: UserDefaults.standard.bool(forKey: HarfUpdater.automaticChecksPreference),
            shortcuts: shortcuts, quickShortcut: QuickShortcut.load(from: defaults), configuration: app.configuration)
        let panel = TerminalSettingsPanel(values: initial)
        app.settingsPanel = panel
        panel.onDismiss = { [weak app] in app?.settingsDidClose() }
        panel.present(from: window, section: section) { [weak self] result in
            guard let self else { return }
            if result.quickShortcut != initial.quickShortcut {
                DispatchQueue.main.async { [weak self] in self?.app.setQuickShortcut(result.quickShortcut) }
            }
            if result.restoreSession != initial.restoreSession { setRestore(result.restoreSession) }
            if result.updates != initial.updates { toggleAutomaticUpdates(nil) }
            if result.notifications != initial.notifications && result.notifications != notifications.enabled {
                toggleNotifications(nil)
            }
            if result.shortcuts != initial.shortcuts {
                result.shortcuts.save(to: defaults)
                for controller in app.windows {
                    controller.shortcuts = result.shortcuts
                    (controller.window as? HarfWindow)?.shortcuts = result.shortcuts
                    controller.updateShortcutLabels()
                }
                app.windows.last?.installMenu()
                app.windows.last?.refreshUpdateMenu()
            }
            if result.preferences != initial.preferences { applyPreferences(result.preferences) }
            guard fonts != result.fonts else { return }
            let saved = app.configuration.fonts(over: result.fonts, restoring: TerminalFonts.load(from: defaults))
            defaults.set(try? JSONEncoder().encode(saved), forKey: TerminalFonts.key)
            for controller in app.windows {
                controller.fonts = result.fonts
                controller.zoom = 0
                controller.applyFonts()
            }
        }
    }

    fileprivate func applyConfiguration(_ config: HarfConfiguration) {
        let nextFonts = config.fonts(over: TerminalFonts.load(from: defaults))
        applyPreferences(config.preferences(over: TerminalPreferences.load(from: defaults)), save: false)
        for controller in app.windows {
            if controller.insets.first?.constant != config.padding {
                for constraint in controller.insets { constraint.constant = config.padding }
                controller.window?.contentView?.layoutSubtreeIfNeeded()
            }
            if controller.fonts != nextFonts {
                controller.fonts = nextFonts
                controller.zoom = 0
                controller.applyFonts()
            }
            let policy: BidiHostPolicy = config.bidi ? .respectTerminal : .legacyLeftToRight
            for tab in controller.tabs {
                for pane in tab.panes where pane.bidiHostPolicy != policy { pane.bidiHostPolicy = policy }
            }
        }
    }

    fileprivate func showConfigurationError(_ error: Error) {
        let detail = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        showMessage("Couldn’t load harf.toml", detail: (app.configurationURL?.path ?? "") + "\n\n" + detail)
    }

    @objc private func toggleLiveReload(_ sender: NSMenuItem) {
        app.toggleLiveReload()
        sender.state = app.liveReload ? .on : .off
    }

    @objc private func reloadConfig(_ sender: Any?) {
        do { try app.reloadConfiguration() } catch { showConfigurationError(error) }
    }

    @objc private func openConfig(_ sender: Any?) {
        guard let url = app.configurationURL else { return }
        do {
            try HarfConfiguration.createIfMissing(at: url)
            if !NSWorkspace.shared.open(url) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        } catch { showConfigurationError(error) }
    }

    private func applyFonts() {
        let settings = displayedFonts
        for tab in tabs {
            for pane in tab.panes { settings.apply(to: pane) }
        }
    }

    @objc private func changeFontSize(_ sender: NSMenuItem) {
        let next = sender.tag == 0 ? 0 : zoom + sender.tag
        guard next != zoom, TerminalFonts.sizes.contains(fonts.size + next) else { return }
        for controller in app.windows {
            controller.zoom = next
            controller.applyFonts()
        }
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
        settings.save(to: defaults)
        for controller in app.windows { controller.terminalColors = settings }
        let scheme = settings.scheme
        guard scheme != previous else { return }
        HarfPalette.apply(scheme)
        for controller in app.windows { controller.refreshColors(scheme) }
    }

    private func refreshColors(_ scheme: TerminalColorScheme) {
        updateBackground()
        sessionStatus.textColor = HarfPalette.muted
        tabStrip.layer?.backgroundColor = HarfPalette.chrome.cgColor
        titleDivider.layer?.backgroundColor = HarfPalette.stroke.cgColor
        for button in tabStrip.titleButtons { button.contentTintColor = HarfPalette.text }
        for (index, tab) in tabs.enumerated() {
            tab.updatePaneHeaders()
            updateTabButton(tab, position: index + 1)
            for pane in tab.panes {
                scheme.apply(to: pane, opacity: backgroundOpacity)
                for case let bar as HarfFindBar in pane.subviews { bar.refreshColors() }
            }
        }
    }

    @objc private func toggleRestore(_ sender: NSMenuItem) {
        let enabled = !WorkspaceSession.enabled(in: defaults)
        setRestore(enabled)
        sender.state = enabled ? .on : .off
    }

    private func setRestore(_ enabled: Bool) {
        defaults.set(enabled, forKey: WorkspaceSession.preference)
        if !enabled { defaults.removeObject(forKey: WorkspaceSession.key) }
    }

    @objc private func showOptions(_ sender: NSButton) {
        let menu = NSMenu()
        addItem("Settings…", to: menu, action: #selector(showSettings(_:)))
        addItem("Keyboard Shortcuts…", to: menu, action: #selector(showShortcuts(_:)))
        addItem("Color Schemes…", to: menu, action: #selector(showColorSchemes(_:)))
        menu.addItem(.separator())
        addItem("Restore Session on Launch", to: menu, action: #selector(toggleRestore(_:)))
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
        guard !app.configuration.keys.contains("terminal.renderer") else { return }
        var next = preferences
        next.metal.toggle()
        applyPreferences(next)
    }

    private func applyPreferences(_ next: TerminalPreferences, save: Bool = true) {
        let previous = preferences
        guard next != previous else { return }
        if save {
            app.configuration.preferences(over: next, restoring: TerminalPreferences.load(from: defaults)).save(to: defaults)
        }
        for controller in app.windows {
            controller.preferences = next
            controller.refreshPreferences(from: previous)
        }
        if previous.metal != next.metal {
            for controller in app.windows {
                if let tab = controller.selectedTab { controller.applyRenderer(to: tab) }
            }
        }
    }

    private func refreshPreferences(from previous: TerminalPreferences) {
        let next = preferences
        if previous.opacity != next.opacity || previous.blur != next.blur { updateBackground() }
        if previous.cursor != next.cursor || previous.scrollback != next.scrollback {
            for tab in tabs {
                for pane in tab.panes { pane.updatePreferences(from: previous, to: next) }
            }
        }
    }

    private func applyRenderer(to tab: TerminalTab) {
        do {
            for pane in tab.panes where pane.isUsingMetalRenderer != preferences.metal {
                try pane.setUseMetal(preferences.metal)
            }
        } catch {
            for controller in app.windows {
                controller.preferences.metal = false
                for pane in controller.selectedTab?.panes ?? [] where pane.isUsingMetalRenderer {
                    try? pane.setUseMetal(false)
                }
            }
            app.configuration.preferences(over: preferences, restoring: TerminalPreferences.load(from: defaults)).save(to: defaults)
            showMessage("Could not change the renderer", detail: error.localizedDescription)
        }
    }

    @objc private func toggleNotifications(_ sender: Any?) {
        guard !app.changingNotificationPermission else { return }
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else {
            showMessage("Open Harf.app to enable notifications", detail: "Build the app bundle with Scripts/build-app.sh.")
            return
        }
        app.changingNotificationPermission = true
        let requested = !notifications.enabled
        Task {
            defer { app.changingNotificationPermission = false }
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
        self.app.automaticUpdatesMenuItem?.state = enabled ? .on : .off
    }

    fileprivate func refreshUpdateMenu() {
        guard let updateMenuItem = app.updateMenuItem else { return }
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
        (source as? HarfTerminalView)?.stopObservingCommands()
        selectedTab?.updatePaneHeaders()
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
        case #selector(toggleLiveReload(_:)):
            menuItem.state = app.liveReload ? .on : .off
            return app.configurationURL != nil
        case #selector(openConfig(_:)), #selector(reloadConfig(_:)):
            return app.configurationURL != nil && window?.attachedSheet == nil && app.settingsPanel?.sheetParent == nil
        case #selector(showPalette(_:)):
            return window?.attachedSheet == nil
        case #selector(showHistory(_:)):
            return inheritedEnvironment["HARF_COMMAND_HISTORY"] != "0" && selectedTab?.focusedPane != nil && window?.attachedSheet == nil
        case #selector(previousCommand(_:)), #selector(nextCommand(_:)), #selector(copyLatestOutput(_:)):
            return selectedTab?.focusedPane?.canBrowseCommands == true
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
        case #selector(toggleRestore(_:)):
            menuItem.state = WorkspaceSession.enabled(in: defaults) ? .on : .off
            return true
        case #selector(toggleMetal(_:)):
            menuItem.state = preferences.metal ? .on : .off
            return selectedTab != nil && !app.configuration.keys.contains("terminal.renderer")
        case #selector(toggleNotifications(_:)):
            menuItem.state = notifications.enabled ? .on : .off
            return !app.changingNotificationPermission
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

    fileprivate func installMenu() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            bar.addItem(item)
            item.submenu = menu
            return menu
        }

        let app = menu("Harf")
        addItem("Settings…", to: app, action: #selector(showSettings(_:)), key: ",")
        addItem("Open Configuration File…", to: app, action: #selector(openConfig(_:)))
        addItem("Reload Configuration", to: app, action: #selector(reloadConfig(_:)))
        addItem("Live Config Reload", to: app, action: #selector(toggleLiveReload(_:)))
        addItem("Keyboard Shortcuts…", to: app, action: #selector(showShortcuts(_:)))
        addItem("Color Schemes…", to: app, action: #selector(showColorSchemes(_:)))
        addItem("Restore Session on Launch", to: app, action: #selector(toggleRestore(_:)))
        app.addItem(.separator())
        self.app.updateMenuItem = addItem("Check for Updates…", to: app, action: #selector(checkForUpdates(_:)))
        self.app.automaticUpdatesMenuItem = addItem("Automatically Check for Updates", to: app,
                                           action: #selector(toggleAutomaticUpdates(_:)))
        self.app.automaticUpdatesMenuItem?.state = UserDefaults.standard.bool(forKey: HarfUpdater.automaticChecksPreference) ? .on : .off
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Harf", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = menu("File")
        addShortcut(.newWindow, to: file, action: #selector(newWindow(_:)))
        addShortcut(.newTab, to: file, action: #selector(addTab(_:)))
        addShortcut(.closePane, to: file, action: #selector(closePaneOrTab(_:)))
        addShortcut(.closeTab, to: file, action: #selector(closeTab(_:)))

        let edit = menu("Edit")
        edit.addItem(withTitle: "Copy", action: #selector(TerminalView.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(TerminalView.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        addShortcut(.find, to: edit, action: #selector(find(_:))).tag = NSTextFinder.Action.showFindInterface.rawValue
        addShortcut(.findNext, to: edit, action: #selector(find(_:))).tag = NSTextFinder.Action.nextMatch.rawValue
        addShortcut(.findPrevious, to: edit, action: #selector(find(_:))).tag = NSTextFinder.Action.previousMatch.rawValue

        let view = menu("View")
        addShortcut(.palette, to: view, action: #selector(showPalette(_:)))
        addItem("Toggle Quick Terminal", to: view, action: #selector(toggleQuick(_:)))
        addItem("Zoom In", to: view, action: #selector(changeFontSize(_:)), key: "+").tag = 1
        let equal = addItem("Zoom In", to: view, action: #selector(changeFontSize(_:)), key: "=")
        equal.tag = 1
        equal.isHidden = true
        equal.allowsKeyEquivalentWhenHidden = true
        addItem("Zoom Out", to: view, action: #selector(changeFontSize(_:)), key: "-").tag = -1
        addItem("Actual Size", to: view, action: #selector(changeFontSize(_:)), key: "0")

        self.app.workspaces.install(in: menu("Workspaces"))

        let terminal = menu("Terminal")
        addCommandItems(to: terminal)
        terminal.addItem(.separator())
        addShortcut(.nextTab, to: terminal, action: #selector(nextTab(_:)))
        addShortcut(.previousTab, to: terminal, action: #selector(previousTab(_:)))
        let numberedItem = NSMenuItem(title: "Select Tab", action: nil, keyEquivalent: "")
        let numberedTabs = NSMenu(title: "Select Tab")
        numberedItem.submenu = numberedTabs
        terminal.addItem(numberedItem)
        for position in 1...9 {
            addItem("Tab \(position)", to: numberedTabs, action: #selector(selectTabByPosition(_:)),
                    key: String(position)).tag = position
        }
        terminal.addItem(.separator())
        addShortcut(.focusPane, to: terminal, action: #selector(focusOtherPane(_:)))
        addShortcut(.zoomPane, to: terminal, action: #selector(togglePaneZoom(_:)))
        terminal.addItem(.separator())
        addItem("Metal Renderer (Experimental)", to: terminal, action: #selector(toggleMetal(_:)))
        addItem("Background Notifications", to: terminal, action: #selector(toggleNotifications(_:)))
        func targets(in menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { item -> [NSMenuItem] in
                if let submenu = item.submenu { return targets(in: submenu) }
                return item.target === self ? [item] : []
            }
        }
        self.app.menuActions = targets(in: bar)
        NSApp.mainMenu = bar
    }

    @discardableResult
    private func addShortcut(_ shortcut: ShortcutAction, to menu: NSMenu, action: Selector,
                             title: String? = nil) -> NSMenuItem {
        let item = addItem(title ?? shortcut.definition.title, to: menu, action: action)
        shortcuts[shortcut].apply(to: item)
        return item
    }

    @discardableResult
    private func addItem(_ title: String, to menu: NSMenu, action: Selector, key: String = "") -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = .command
        return item
    }
}
