import AppKit
import Darwin
import Metal
import SwiftTerm
import Testing
@testable import Harf

@MainActor
@Suite(.serialized)
struct HarfTests {
    @Test func updateVersionComparisonHandlesMultipleDigits() {
        #expect(HarfUpdater.isNewer("0.10.0", than: "0.9.9"))
        #expect(HarfUpdater.isNewer("1.0", than: "0.99.99"))
        #expect(!HarfUpdater.isNewer("0.5.0", than: "0.5.0"))
        #expect(!HarfUpdater.isNewer("0.4.9", than: "0.5.0"))
        #expect(HarfUpdater.isNewer("v0.6.0-beta.1", than: "0.5.0"))
    }

    @Test func shellEnvironmentPreservesPathAndUsesUTF8Fallback() {
        let environment = shellEnvironment(from: ["PATH": "/opt/homebrew/bin:/usr/bin", "TERM": "dumb"])
        #expect(environment.contains("PATH=/opt/homebrew/bin:/usr/bin"))
        #expect(environment.contains("TERM=xterm-256color"))
        #expect(environment.contains("COLORTERM=truecolor"))
        #expect(environment.contains("LANG=en_US.UTF-8"))
        #expect(!environment.contains("TERM=dumb"))
        #expect(shellEnvironment(from: ["LANG": "ar_EG.UTF-8"]).contains("LANG=ar_EG.UTF-8"))
    }

    @Test func mixedTextRendersAndSelectionReturnsLogicalText() throws {
        let view = terminalView()
        let text = "مرحبًا Harf 123 (ملف.swift) 👋"
        view.feed(text: text)
        #expect(!view.isUsingMetalRenderer)
        let state = view.terminalStateSnapshot()
        #expect(state.visibleRows.first?.text.trimmingCharacters(in: .whitespaces) == text)

        let bidi = try bitmap(view)
        view.bidiHostPolicy = .legacyLeftToRight
        let ltr = try bitmap(view)
        #expect(bidi != ltr)
        view.bidiHostPolicy = .respectTerminal

        // Selecting the whole row also covers the trailing cell of the wide emoji.
        view.setSelectionRange(
            start: Position(col: 0, row: 0),
            end: Position(col: state.dimensions.cols - 1, row: 0)
        )
        #expect(view.getSelection()?.trimmingCharacters(in: .whitespaces) == text)
    }

    @Test func rtlCaretAndVisualDoubleClick() async throws {
        let view = terminalView()
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.feed(text: "مرحبا عالم")
        try await waitUntil { view.caretFrame.minX > view.bounds.midX }

        let state = view.terminalStateSnapshot()
        #expect(state.cursor.col == 10)
        let rtlCaret = view.caretFrame
        view.bidiHostPolicy = .legacyLeftToRight
        try await waitUntil { view.caretFrame.minX < rtlCaret.minX }
        let cellWidth = view.caretFrame.width
        #expect(abs(view.caretFrame.minX - 10 * cellWidth) < 1)

        view.bidiHostPolicy = .respectTerminal
        try await waitUntil { abs(view.caretFrame.minX - rtlCaret.minX) < 1 }
        let point = view.convert(
            NSPoint(x: (CGFloat(state.dimensions.cols) - 2.5) * cellWidth, y: rtlCaret.midY),
            to: nil
        )
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1
        ))
        view.mouseDown(with: click)
        #expect(view.getSelection() == "مرحبا")
    }

    @Test func realPTYExchangesUnicodeAndReportsGridSize() async throws {
        let view = terminalView()
        let size = view.terminalStateSnapshot().dimensions
        view.startProcess(
            executable: "/bin/zsh",
            args: ["-f", "-c", """
                test -t 0 && test -t 1 || exit 2
                stty -echo
                printf 'ready:%s\\n' "$(stty size)"
                IFS= read -r input || exit 3
                printf 'reply:%s\\n' "$input"
                """],
            environment: shellEnvironment(from: ["PATH": "/usr/bin:/bin"])
        )
        defer { view.terminate() }
        try await waitUntil { view.visibleRowsText(0..<size.rows).contains { $0.contains("ready:\(size.rows) \(size.cols)") } }
        view.send(data: Array("ملف Harf ١٢٣\r".utf8)[...])
        try await waitUntil { view.visibleRowsText(0..<size.rows).contains { $0.contains("reply:ملف Harf ١٢٣") } }
        try await waitUntil { !view.process.running }
    }

    @Test func alternateScreenRedrawPreservesNormalBuffer() {
        let view = terminalView()
        view.feed(text: "normal: مرحبا")
        view.feed(text: "\u{001B}[?1049h\u{001B}[3;1Hold")
        view.feed(text: "\u{001B}[3;1H\u{001B}[2Kجديد Harf 123")
        let alternate = view.terminalStateSnapshot()
        #expect(alternate.visibleRows[2].text.trimmingCharacters(in: .whitespaces) == "جديد Harf 123")
        #expect(!alternate.visibleRows.contains { $0.text.contains("normal:") })

        view.feed(text: "\u{001B}[?1049l")
        #expect(view.visibleRowsText(0..<1).first?.trimmingCharacters(in: .whitespaces) == "normal: مرحبا")
    }

    @Test func fileDropQuotesPathsAsSingleShellArguments() throws {
        let paths = ["/tmp/ملف باسم's.swift", "/tmp/$(printf unexpected) #100% [test]"]
        let escaped = try #require(escapedFilePaths(paths.map { URL(fileURLWithPath: $0) }))
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-f", "-c", "printf '%s\\n' " + escaped]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(shell.terminationStatus == 0)
        #expect(result == paths.joined(separator: "\n") + "\n")
        #expect(escapedFilePaths([URL(fileURLWithPath: "/tmp/new\nline")]) == nil)
        #expect(escapedFilePaths([URL(string: "https://example.test/file")!]) == nil)
        #expect(escapedFilePaths([]) == nil)
    }

    @Test func activityGateCoalescesAndInvalidatesQueuedUpdates() throws {
        let activity = TabActivity()
        #expect(activity.recordOutput() == nil)
        activity.setHidden(true)
        let hiddenGeneration = try #require(activity.recordOutput())
        #expect(activity.recordOutput() == nil)
        activity.setHidden(false)
        #expect(!activity.isCurrent(hiddenGeneration))
        #expect(activity.recordOutput() == nil)
        activity.setHidden(true)
        let newGeneration = try #require(activity.recordOutput())
        #expect(activity.isCurrent(newGeneration))
        #expect(newGeneration != hiddenGeneration)
    }

    @Test func inheritedLinkLookupHandlesPlainAndOSC8URLs() {
        let model = HeadlessTerminal(onEnd: { _ in })
        model.terminal.feed(text: "forward: https://example.test/arabic\r\n")
        model.terminal.feed(text: "\u{001B}]8;;https://example.test/target\u{0007}link\u{001B}]8;;\u{0007}")
        #expect(model.terminal.link(
            at: .screen(Position(col: 13, row: 0)), mode: .explicitAndImplicit
        ) == "https://example.test/arabic")
        let osc = model.terminal.link(at: .screen(Position(col: 1, row: 1)), mode: .explicitOnly)
        #expect(osc?.contains("https://example.test/target") == true)
        let request = TerminalLinkRequest(link: "https://example.test/target", params: [:], isExplicit: true)
        #expect(request.isAllowedByDefaultPolicy())
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func rendererSwitchKeepsArabicGrid() throws {
        let view = terminalView()
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.orderOut(nil) }
        window.orderFront(nil)

        view.feed(text: "مرحبًا Harf 123")
        let original = view.terminalStateSnapshot().visibleRows
        try view.setUseMetal(true)
        #expect(view.isUsingMetalRenderer)
        #expect(view.terminalStateSnapshot().visibleRows == original)
        try view.setUseMetal(false)
        #expect(!view.isUsingMetalRenderer)
        #expect(view.terminalStateSnapshot().visibleRows == original)
    }

    @Test func tabsAndSplitKeepTheirOwnPTYAndFocus() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        var closeWarnings: [String] = []
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], runCloseAlert: { alert in
            closeWarnings.append(alert.messageText)
            return .alertFirstButtonReturn
        })
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            app.windows.first(where: { $0.title == "Harf" })?.orderOut(nil)
            app.mainMenu = previousMenu
        }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let first = try #require(delegate.selectedTab)
        let firstPane = try #require(first.panes.first)
        let window = try #require(first.split.window)
        let width = firstPane.terminalStateSnapshot().dimensions.cols
        #expect(width > 50)
        #expect(firstPane.process.running)

        let directory = "/private/tmp"
        firstPane.send(data: Array("cd /private/tmp\r".utf8)[...])
        try await waitUntil { TerminalSessionTitle.workingDirectory(shellPID: firstPane.process.shellPid) == directory }

        delegate.addTab(nil)
        let second = try #require(delegate.selectedTab)
        let secondPane = try #require(second.panes.first)
        try await waitUntil { TerminalSessionTitle.workingDirectory(shellPID: secondPane.process.shellPid) == directory }
        #expect(second !== first)
        #expect(first.split.window == nil)
        #expect(firstPane.process.running)

        firstPane.send(data: Array("printf 'background-activity\\n'\r".utf8)[...])
        try await waitUntil { first.hasUnreadOutput }
        try performMenuItem("Terminal", "Previous Tab")
        #expect(delegate.selectedTab === first)
        #expect(!first.hasUnreadOutput)
        #expect(window.firstResponder === firstPane)

        try performSplitShortcut(in: window, below: false)
        #expect(first.split.isVertical)
        let childPID: pid_t
        do {
            let newPane = try #require(first.panes.last)
            #expect(newPane !== firstPane)
            #expect(newPane.process.running)
            childPID = newPane.process.shellPid
            #expect(firstPane.terminalStateSnapshot().dimensions.cols < width)
            #expect(newPane.terminalStateSnapshot().dimensions.cols > 20)
            #expect(window.firstResponder === newPane)

            try await waitUntil { TerminalSessionTitle.workingDirectory(shellPID: childPID) == directory }
            let splitWidths = first.split.arrangedSubviews.map { $0.frame.width }
            try performMenuItem("Terminal", "Zoom Pane")
            #expect(first.isZoomed)
            #expect(firstPane.isHiddenOrHasHiddenAncestor)
            #expect(newPane.terminalStateSnapshot().dimensions.cols >= width)
            #expect(window.firstResponder === newPane)

            let zoomShortcut = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ))
            #expect(window.performKeyEquivalent(with: zoomShortcut))
            #expect(!first.isZoomed)
            #expect(first.split.arrangedSubviews.map { $0.frame.width } == splitWidths)
            #expect(newPane.process.shellPid == childPID)

            newPane.send(data: Array("sleep 20\r".utf8)[...])
            try await waitUntil { TerminalSessionTitle.hasRunningCommand(shellPID: childPID) }
            try performMenuItem("File", "Close Pane or Tab")
            #expect(closeWarnings == ["A command is still running"])
            #expect(first.panes.count == 2)
            #expect(newPane.process.running)
            newPane.send(data: [3][...])
            try await waitUntil { !TerminalSessionTitle.hasRunningCommand(shellPID: childPID) }
            newPane.send(data: Array("sleep 20 &\r".utf8)[...])
            try await waitUntil { TerminalSessionTitle.hasRunningCommand(shellPID: childPID) }
            newPane.send(data: Array("kill $!\r".utf8)[...])
            try await waitUntil { !TerminalSessionTitle.hasRunningCommand(shellPID: childPID) }

            newPane.feed(text: "\r\nاختبار Harf للبحث\r\n")
            try performMenuItem("Edit", "Find…")
            #expect(newPane.subviews.contains { $0 is any TerminalFindBar })
            #expect(newPane.findNext("اختبار"))
            #expect(newPane.getSelection() == "اختبار")

            if MTLCreateSystemDefaultDevice() != nil {
                try performMenuItem("Terminal", "Metal Renderer (Experimental)")
                #expect(newPane.isUsingMetalRenderer)
            }
            try performMenuItem("File", "Close Pane or Tab")
            try await waitUntil { !newPane.isUsingMetalRenderer }
        }
        #expect(childPID > 0)
        // Dropping the view releases SwiftTerm’s process owner and triggers its reaper.
        try await waitUntil { kill(childPID, 0) == -1 && errno == ESRCH }
        #expect(first.panes.count == 1)
        #expect(first.panes.first === firstPane)
        #expect(window.firstResponder === firstPane)
        try performMenuItem("File", "Close Tab")
        #expect(delegate.selectedTab === second)
        #expect(delegate.tabs.count == 1)
    }

    @Test func numberedShortcutsAndContextMenusUseTheIntendedTab() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ])
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let first = try #require(delegate.selectedTab)
        let window = try #require(first.split.window)
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            window.orderOut(nil)
            app.mainMenu = previousMenu
        }
        let content = try #require(window.contentView)
        let tools = buttons(in: content)
        let plus = try #require(tools.first { $0.accessibilityLabel() == "New Tab (⌘T)" })
        #expect(plus.isHiddenOrHasHiddenAncestor)
        #expect(!tools.contains { $0.accessibilityLabel() == "Split Right (⌘D)" })
        #expect(!tools.contains { $0.accessibilityLabel() == "Split Below (⌘⇧D)" })

        try performMenuItem("File", "New Tab")
        let second = try #require(delegate.selectedTab)
        #expect(second !== first)
        #expect(!plus.isHiddenOrHasHiddenAncestor)
        let firstTab = try #require(buttons(in: content).first { button in
            button.tag == first.number && button.accessibilityLabel()?.hasPrefix("Close ") == false
        })
        let secondTab = try #require(buttons(in: content).first { button in
            button.tag == second.number && button.accessibilityLabel()?.hasPrefix("Close ") == false
        })
        try click(firstTab.convert(NSPoint(x: firstTab.bounds.midX, y: firstTab.bounds.midY), to: nil), in: window)
        #expect(delegate.selectedTab === first)
        try click(secondTab.convert(NSPoint(x: secondTab.bounds.midX, y: secondTab.bounds.midY), to: nil), in: window)
        #expect(delegate.selectedTab === second)
        try click(secondTab.convert(NSPoint(x: secondTab.bounds.midX, y: secondTab.bounds.midY), to: nil),
                  in: window, count: 2)
        #expect(delegate.tabs.count == 2)
        try click(content.convert(NSPoint(x: content.bounds.midX, y: content.bounds.maxY - 18), to: nil),
                  in: window, count: 2)
        #expect(delegate.tabs.count == 3)
        let third = try #require(delegate.selectedTab)
        try performCommandNumber(1, in: window)
        #expect(delegate.selectedTab === first)
        try performCommandNumber(2, in: window)
        #expect(delegate.selectedTab === second)
        try performCommandNumber(3, in: window)
        #expect(delegate.selectedTab === third)
        try performCommandNumber(2, in: window)

        let secondPane = try #require(second.panes.first)
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let firstMenu = try #require(secondPane.menu(for: click))
        try performContextItem("Split Right", in: firstMenu)
        #expect(second.split.isVertical)
        let pids = second.panes.map { $0.process.shellPid }
        #expect(pids.count == 2)
        let terminalMenu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "Terminal" })
        #expect(!terminalMenu.items.contains { $0.title == "Split Right" || $0.title == "Split Below" })
        try performSplitShortcut(in: window, below: true)
        #expect(second.split.isVertical)
        #expect(second.panes.count == 3)
        #expect(Array(second.panes.prefix(2)).map { $0.process.shellPid } == pids)
        let rightBranch = try #require(second.split.arrangedSubviews.last as? HarfSplitView)
        #expect(!rightBranch.isVertical)
        #expect(rightBranch.arrangedSubviews.count == 2)
        let newest = try #require(second.panes.last)
        #expect(window.firstResponder === newest)
        try performMenuItem("Terminal", "Focus Next Pane")
        #expect(window.firstResponder === secondPane)
        #expect(second.panes.allSatisfy { $0.terminalStateSnapshot().dimensions.rows > 5 })

        let closeFirst = try #require(buttons(in: content).first {
            $0.tag == first.number && $0.accessibilityLabel()?.hasPrefix("Close ") == true
        })
        let tabMenu = try #require(closeFirst.menu)
        #expect(tabMenu.item(withTitle: "Rename Tab…") != nil)
        closeFirst.performClick(nil)
        #expect(delegate.selectedTab === second)
        #expect(delegate.tabs.count == 2)
        try performCommandNumber(2, in: window)
        #expect(delegate.selectedTab === third)
        try performMenuItem("File", "Close Tab")
        #expect(delegate.selectedTab === second)
        #expect(delegate.tabs.count == 1)
        #expect(plus.isHiddenOrHasHiddenAncestor)

        let leftOrTop = try #require(second.panes.first)
        let last = try #require(second.panes.last)
        window.makeFirstResponder(last)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let context = try #require(leftOrTop.menu(for: event))
        #expect(window.firstResponder === leftOrTop)
        for title in ["Copy", "Paste", "Find…", "New Tab", "Split Right", "Split Below", "Close Pane"] {
            #expect(context.item(withTitle: title) != nil)
        }
        let close = try #require(context.item(withTitle: "Close Pane"))
        #expect(NSApp.sendAction(try #require(close.action), to: close.target, from: close))
        #expect(second.panes.count == 2)
        #expect(!second.split.isVertical)
        #expect(second.split.arrangedSubviews.allSatisfy { $0 is HarfPaneFrame })
        #expect(second.panes.last === last)
        #expect(second.panes.first?.process.shellPid == pids.last)
        #expect(window.firstResponder === second.panes.first)
        try performMenuItem("File", "Close Pane or Tab")
        #expect(second.panes.count == 1)
        #expect(second.panes.first === last)
        #expect(window.firstResponder === last)
    }

    @Test func apprenticeDefaultUsesTheExactTerminalColorsPalette() throws {
        let expected: [UInt32] = [
            0x1C1C1C, 0xAF5F5F, 0x5F875F, 0x87875F, 0x5F87AF, 0x5F5F87, 0x5F8787, 0x6C6C6C,
            0x444444, 0xFF8700, 0x87AF87, 0xFFFFAF, 0x87AFD7, 0x8787AF, 0x5FAFAF, 0xFFFFFF
        ]
        let view = terminalView()
        let live = try #require(view.terminalContentSnapshot(region: .viewport))
        #expect(Array(live.palette.prefix(16)) == expected.map { TerminalRGB($0).terminalColor })
        #expect(live.foregroundColor == TerminalRGB(0xBCBCBC).terminalColor)
        #expect(live.backgroundColor == TerminalRGB(0x262626).terminalColor)
        #expect(TerminalRGB(nativeColor: view.selectedTextBackgroundColor)?.hex == "#87AFD7")
        #expect(TerminalRGB(nativeColor: view.selectedTextForegroundColor)?.hex == "#262626")
        #expect(TerminalRGB(nativeColor: view.caretColor)?.hex == "#BCBCBC")
        #expect(view.caretTextColor.flatMap(TerminalRGB.init(nativeColor:))?.hex == "#262626")
    }

    @Test func colorEditorAppliesToOpenAndNewTabsAndPersists() async throws {
        let suite = "com.siliconile.harf.tests.colors.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(TerminalColorSettings.load(from: defaults).choice == .apprentice)

        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], colorDefaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let original = try #require(delegate.selectedTab)
        let window = try #require(original.split.window)
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            window.orderOut(nil)
            app.mainMenu = previousMenu
        }

        delegate.addTab(nil)
        let second = try #require(delegate.selectedTab)
        try performMenuItem("Harf", "Color Schemes…")
        let panel = try #require(window.attachedSheet)
        let content = try #require(panel.contentView)
        let controls = descendants(of: content)
        let foreground = try #require(controls.compactMap { $0 as? NSColorWell }.first {
            $0.accessibilityLabel() == "Text"
        })
        let red = try #require(controls.compactMap { $0 as? NSColorWell }.first {
            $0.accessibilityLabel() == "Normal Red"
        })
        #expect(controls.compactMap { $0 as? NSColorWell }.count == 22)
        foreground.color = TerminalRGB(0xE2CEAA).nativeColor
        red.color = TerminalRGB(0xE75672).nativeColor
        #expect(NSApp.sendAction(try #require(foreground.action), to: foreground.target, from: foreground))
        #expect(NSApp.sendAction(try #require(red.action), to: red.target, from: red))
        #expect(TerminalColorSettings.load(from: defaults).choice == .apprentice)

        let apply = try #require(buttons(in: content).first { $0.title == "Apply" })
        apply.performClick(nil)
        try await waitUntil { TerminalColorSettings.load(from: defaults).choice == .custom }

        let saved = TerminalColorSettings.load(from: defaults)
        #expect(saved.scheme.foreground == TerminalRGB(0xE2CEAA))
        #expect(saved.scheme.ansi[1] == TerminalRGB(0xE75672))
        delegate.addTab(nil)
        let third = try #require(delegate.selectedTab)
        for tab in [original, second, third] {
            let pane = try #require(tab.focusedPane)
            let live = try #require(pane.terminalContentSnapshot(region: .viewport))
            #expect(live.foregroundColor == saved.scheme.foreground.terminalColor)
            #expect(live.palette[1] == saved.scheme.ansi[1].terminalColor)
        }
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func performCommandNumber(_ number: Int, in window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: String(number),
            charactersIgnoringModifiers: String(number), isARepeat: false, keyCode: 17 + UInt16(number)
        ))
        #expect(NSApp.mainMenu?.performKeyEquivalent(with: event) == true)
    }

    private func click(_ point: NSPoint, in window: NSWindow, count: Int = 1) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                clickCount: count, pressure: type == .leftMouseDown ? 1 : 0
            ))
            window.sendEvent(event)
        }
    }

    private func performSplitShortcut(in window: NSWindow, below: Bool) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: below ? [.command, .shift] : .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: below ? "D" : "d", charactersIgnoringModifiers: below ? "D" : "d",
            isARepeat: false, keyCode: 2
        ))
        #expect(window.performKeyEquivalent(with: event))
    }

    private func performContextItem(_ title: String, in menu: NSMenu) throws {
        let item = try #require(menu.item(withTitle: title))
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
    }

    private func buttons(in view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }

    private func performMenuItem(_ menu: String, _ title: String) throws {
        let item = try #require(NSApp.mainMenu?.items.compactMap(\.submenu)
            .first { $0.title == menu }?.item(withTitle: title))
        let action = try #require(item.action)
        #expect(NSApp.sendAction(action, to: item.target, from: item))
    }

    private func terminalView() -> LocalProcessTerminalView {
        _ = NSApplication.shared
        let view = makeTerminal(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        view.suspendsRenderingWhenNotVisible = false
        return view
    }

    private func bitmap(_ view: TerminalView) throws -> Data {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }
}
