import AppKit
import Carbon.HIToolbox
import CryptoKit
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

    @Test func releaseMetadataMustMatchRepositoryAndDigest() throws {
        let digest = String(repeating: "a", count: 64)
        let json = """
        {"tag_name":"v1.2.3","html_url":"https://github.com/siliconile/Harf/releases/tag/v1.2.3",
         "assets":[{"name":"Harf-1.2.3-macOS-arm64.zip","digest":"sha256:\(digest)",
         "browser_download_url":"https://github.com/siliconile/Harf/releases/download/v1.2.3/Harf-1.2.3-macOS-arm64.zip"}]}
        """
        let release = try HarfUpdater.parseRelease(Data(json.utf8), current: "1.1")
        #expect(release?.sha256 == digest)
        #expect(try HarfUpdater.parseRelease(Data(json.utf8), current: "1.2.3") == nil)
        for (original, replacement) in [("github.com", "example.org"), ("releases/download", "other"),
                                        ("1.2.3", "1..3"), (digest, String(repeating: "x", count: 64))] {
            let invalid = json.replacingOccurrences(of: original, with: replacement)
            #expect(throws: (any Error).self) {
                try HarfUpdater.parseRelease(Data(invalid.utf8), current: "1.1")
            }
        }
        #expect(HarfUpdater.isNewer("v2.0", than: "1.9"))
    }

    @Test func updateChecksumCoversPartialLastChunk() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let data = Data(repeating: 42, count: 1024 * 1024 + 17)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(try HarfUpdateInstaller.sha256(of: url) == expected)
    }

    @Test func findBarFitsNarrowPane() throws {
        let pane = makeTerminal(frame: NSRect(x: 0, y: 0, width: 180, height: 230))
        defer { pane.closeSession() }
        pane.runFindAction(.showFindInterface)
        pane.layoutSubtreeIfNeeded()
        let bar = try #require(pane.subviews.compactMap { $0 as? HarfFindBar }.first)
        #expect(pane.bounds.contains(bar.frame))
        let field = try #require(descendants(of: bar).compactMap { $0 as? NSSearchField }.first)
        #expect(field.bounds.width >= 40)
    }

    @Test func terminalOutputCannotAccessClipboard() throws {
        let pane = makeTerminal(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        defer { pane.closeSession() }
        let delegate = try #require(pane.terminalDelegate)
        try #require(delegate !== pane)
        #expect(delegate.clipboardRead(source: pane) == nil)
        #expect(delegate.kittyClipboardCapabilities(source: pane).isEmpty)
    }

    @Test func lowContrastPaletteKeepsChromeReadable() {
        let original = HarfPalette.scheme
        defer { HarfPalette.apply(original) }
        var scheme = TerminalColorScheme.apprentice
        scheme.background = TerminalRGB(0xFFFFFF)
        scheme.foreground = scheme.background
        scheme.ansi[12] = scheme.background
        HarfPalette.apply(scheme)
        #expect(HarfPalette.text == NSColor.black)
        #expect(HarfPalette.accent == NSColor.black)
        #expect(HarfPalette.scheme == scheme)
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

    @Test func shellIntegrationLaunchesLoginShells() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for shell in ["zsh", "bash"] {
            let profile = home.appendingPathComponent(shell == "zsh" ? ".zlogin" : ".bash_profile")
            try "PS1='HARF_READY>'".write(to: profile, atomically: true, encoding: .utf8)
            let executable = "/bin/" + shell
            let launch = ShellLaunch(executable: executable, inherited: ["HOME": home.path, "PATH": "/usr/bin:/bin"])
            let view = try #require(terminalView() as? HarfTerminalView)
            let rows = view.terminalStateSnapshot().dimensions.rows
            view.startProcess(executable: executable, args: launch.arguments, environment: launch.environment,
                              execName: "-" + shell, currentDirectory: home.path)
            defer { view.terminate() }
            try await waitUntil { view.visibleRowsText(0..<rows).contains { $0.contains("HARF_READY>") } }
            view.send(data: Array("echo loaded=$__harf_loaded dir=${ZDOTDIR-unset}\r".utf8)[...])
            try await waitUntil { view.visibleRowsText(0..<rows).contains { $0.contains("loaded=1 dir=unset") } }
            try await waitUntil {
                if case .finished(0, _) = view.command { return true }
                return false
            }
            let clipboard = NSPasteboard.withUniqueName()
            defer { clipboard.releaseGlobally() }
            #expect(view.copyLatestOutput(to: clipboard))
            let copied = try #require(clipboard.string(forType: .string))
            #expect(copied.trimmingCharacters(in: .whitespacesAndNewlines) == "loaded=1 dir=unset")
            view.send(data: Array("sleep 0.3; false\r".utf8)[...])
            try await waitUntil { view.command.summary == "Running" }
            try await waitUntil {
                if case .finished(1, let duration) = view.command { return duration >= .milliseconds(200) }
                return false
            }
            #expect(view.command.summary?.contains("Exit 1") == true)
        }
    }

    @Test func commandMarkersHandleFishMetadataAndMissingStatus() {
        let start = ContinuousClock.now
        var state = ShellCommand.unavailable
        state.receive(Array("D;0".utf8), now: start)
        #expect(state == .unavailable)
        state.receive(Array("A;click_events=1".utf8), now: start)
        #expect(state == .ready)
        state.receive(Array("C;cmdline_url=ignored".utf8), now: start)
        state.receive(Array("C".utf8), now: start + .seconds(1))
        state.receive(Array("A;k=r".utf8), now: start + .seconds(1))
        state.receive(Array("D;127".utf8), now: start + .seconds(2))
        state.receive(Array("A".utf8), now: start + .seconds(2))
        #expect(state == .finished(code: 127, duration: .seconds(2)))
        for marker in ["D", "D;abc", "D;256", "D;0000"] {
            state.receive([67], now: start)
            state.receive(Array(marker.utf8), now: start)
            #expect(state == .finished(code: nil, duration: .zero))
        }
    }

    @Test func coalescedCommandsStayIsolatedAndStopOnClose() async throws {
        let left = makeTerminal(frame: .zero)
        let right = makeTerminal(frame: .zero)
        defer { right.closeSession() }
        left.feed(text: "\u{1B}]133;C\u{7}\u{1B}]133;D;")
        left.feed(text: "42\u{1B}\\")
        right.feed(text: "\u{1B}]133;C\u{7}")
        try await waitUntil { left.command.atPrompt && right.command.summary == "Running" }
        #expect(left.command.summary?.contains("Exit 42") == true)
        left.closeSession()
        left.feed(text: "\u{1B}]133;C\u{7}")
        right.feed(text: "\u{1B}]133;D;0\u{7}")
        try await waitUntil { right.command.atPrompt }
        #expect(left.command == .unavailable)
    }

    @Test func commandHistoryIsBoundedAndRejectsUnsafeInput() {
        let monitor = ShellCommandMonitor()
        let start = ContinuousClock.now
        func emit(_ payload: String, _ seconds: Int = 0) {
            _ = monitor.record(TerminalOscEvent(code: 133, payload: Array(payload.utf8)), now: start + .seconds(seconds))
        }
        for invalid in ["", "%20private", "a%0Db", "a%0Ab", "a%1Bb", "%FF", "x%E2%80%A8y", String(repeating: "x", count: 2049)] {
            emit("C;cmdline_url=" + invalid)
            emit("D;0")
        }
        #expect(monitor.history.isEmpty)
        for index in 0..<201 {
            emit("C;cmdline_url=echo%20\(index)")
            emit("D;0")
        }
        emit("C;cmdline_url=echo%20حرف%3B%20100%25")
        emit("D;7", 2)
        #expect(monitor.history.count == 200)
        #expect(monitor.history.last?.text == "echo 2")
        #expect(monitor.history.first == CommandRecord(text: "echo حرف; 100%", result: .finished(code: 7, duration: .seconds(2))))
        emit("C;cmdline_url=interrupted")
        monitor.clearHistory()
        emit("D;1")
        monitor.clearHistory(enabled: false)
        emit("C;cmdline_url=disabled")
        emit("D;0")
        #expect(monitor.history.isEmpty)
    }

    @Test func longCompletionSurvivesBatchedCommandsOnlyOnce() {
        let monitor = ShellCommandMonitor()
        let start = ContinuousClock.now
        func emit(_ payload: String, _ seconds: Int) {
            _ = monitor.record(TerminalOscEvent(code: 133, payload: Array(payload.utf8)), now: start + .seconds(seconds))
        }
        emit("C", 0)
        emit("D;0", 9)
        #expect(monitor.take().longCompletion == nil)
        emit("C", 10)
        emit("D;2", 20)
        emit("D;2", 21)
        emit("A", 21)
        emit("C", 22)
        let result = monitor.take()
        #expect(result.command == .running(start + .seconds(22)))
        #expect(result.longCompletion == .finished(code: 2, duration: .seconds(10)))
        #expect(monitor.take().longCompletion == nil)
    }

    @Test func gutterCannotPaintOverTerminalText() throws {
        let pane = makeTerminal(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        defer { pane.closeSession() }
        let frame = HarfPaneFrame(terminal: pane)
        frame.layoutSubtreeIfNeeded()
        #expect(pane.marks.clipsToBounds)
        #expect(pane.marks.frame.maxX == pane.frame.minX)
        let pixels = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 16,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: pixels))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let dirty = NSRect(x: 0, y: 0, width: 64, height: 16)
        context.cgContext.clear(dirty)
        pane.marks.draw(dirty)
        #expect(pixels.colorAt(x: 4, y: 8)?.alphaComponent == 1)
        #expect(pixels.colorAt(x: 24, y: 8)?.alphaComponent == 0)
    }

    @Test func marksSelectAndCopyTheClickedCommand() async throws {
        let pane = makeTerminal(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        let board = NSPasteboard.withUniqueName()
        defer { pane.closeSession(); board.releaseGlobally() }
        let prompt = "\u{1b}]133;A\u{7}$ \u{1b}]133;B\u{7}"
        let begin = "\r\n\u{1b}]133;C\u{7}"
        let end = "\r\n\u{1b}]133;D;"
        pane.feed(text: prompt + "first" + begin + "one" + end + "7\u{7}" +
                  prompt + "second" + begin + "اتنين" + end + "0\u{7}" + prompt)
        try await waitUntil { pane.marks.visible.count == 2 }
        #expect(pane.marks.visible == [.init(row: 0, code: 7), .init(row: 2, code: 0)])
        #expect(pane.marks.activate(row: 2))
        #expect(pane.getSelection()?.contains("اتنين") == true)
        #expect(pane.marks.activate(row: 0, copyTo: board))
        let copied = board.string(forType: .string)
        #expect(copied?.trimmingCharacters(in: .whitespacesAndNewlines) == "one")
        pane.feed(text: "\u{1b}[?1049h")
        #expect(!pane.marks.activate(row: 0, copyTo: board))
        #expect(board.string(forType: .string) == copied)
        pane.feed(text: "\u{1b}[?1049l" + String(repeating: "line\r\n", count: 40))
        pane.marks.refresh()
        #expect(pane.marks.visible.isEmpty)
        pane.scrollTo(row: 0)
        pane.marks.refresh()
        #expect(pane.marks.activate(row: 0))
        pane.resize(cols: 40, rows: 10)
        pane.marks.refresh()
        #expect(pane.marks.visible.isEmpty)
    }

    @Test func commandNavigationAndCopyUseOnlyRetainedOutput() async throws {
        let pane = makeTerminal(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        let board = NSPasteboard.withUniqueName()
        defer { pane.closeSession(); board.releaseGlobally() }
        board.setString("untouched", forType: .string)
        #expect(!pane.copyLatestOutput(to: board))
        let prompt = "\u{1b}]133;A\u{7}$ \u{1b}]133;B\u{7}"
        let begin = "\r\n\u{1b}]133;C\u{7}"
        let end = "\r\n\u{1b}]133;D;0\u{7}"
        pane.feed(text: prompt + "first" + begin + "one" + end)
        pane.feed(text: prompt + "second" + begin + "مرحبا Harf\r\n\r\nlast" + end + prompt)
        try await waitUntil { pane.command.atPrompt }
        #expect(pane.navigateCommand(previous: true))
        #expect(pane.getSelection()?.contains("مرحبا Harf") == true)
        #expect(pane.navigateCommand(previous: true))
        #expect(pane.getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines) == "one")
        #expect(pane.navigateCommand(previous: false))
        #expect(pane.getSelection()?.contains("last") == true)
        #expect(board.string(forType: .string) == "untouched")
        #expect(pane.copyLatestOutput(to: board))
        let text = try #require(board.string(forType: .string))
        #expect(text.trimmingCharacters(in: .whitespacesAndNewlines) == "مرحبا Harf\n\nlast")
        pane.feed(text: "\u{1b}[?1049h")
        #expect(!pane.navigateCommand(previous: true))
        #expect(!pane.copyLatestOutput(to: board))
        #expect(board.string(forType: .string) == text)
        pane.feed(text: "\u{1b}[?1049l")
        pane.feed(text: "third" + begin + String(repeating: "line\r\n", count: 40) + "tail" + end + prompt)
        try await waitUntil { pane.scrollPosition == 1 }
        #expect(pane.navigateCommand(previous: true))
        #expect(pane.scrollPosition < 1)
        #expect(pane.getSelection()?.contains("tail") == true)
        #expect(pane.navigateCommand(previous: true))
        #expect(pane.getSelection()?.contains("مرحبا Harf") == true)
    }

    @Test func shellIntegrationFallbacksAndFishQuoting() throws {
        let directory = try #require(ShellLaunch.directory)
        let base = ["ZDOTDIR": "/custom", "PROMPT_COMMAND": "existing"]
        for shell in ["bash", "fish", "zsh", "sh"] {
            let disabled = base.merging(["HARF_SHELL_INTEGRATION": "0"]) { _, new in new }
            for (env, resources) in [(disabled, directory), (base, nil)] {
                let launch = ShellLaunch(executable: shell, inherited: env, directory: resources)
                #expect(launch.arguments.isEmpty)
                #expect(Set(launch.environment) == Set(shellEnvironment(from: env)))
            }
        }
        let fish = ShellLaunch(executable: "/opt/homebrew/bin/fish", inherited: base)
        #expect(fish.arguments == ["--init-command", "source '\(directory.path)/harf.fish'"])
        let zsh = ShellLaunch(executable: "/bin/zsh", inherited: base)
        #expect(zsh.environment.contains("HARF_ORIGINAL_ZDOTDIR=/custom"))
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

    @Test func sourceLocationCommandClickUsesCheckedTarget() async throws {
        let view = try #require(terminalView() as? HarfTerminalView)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        var opened: [TerminalFileLink] = []
        view.openFileLink = { opened.append($0) }
        view.feed(text: "/etc/hosts:12:3")
        try await waitUntil { view.caretFrame.minX > 40 }
        let point = view.convert(NSPoint(x: 3 * view.caretFrame.width, y: view.caretFrame.midY), to: nil)
        for flags: NSEvent.ModifierFlags in [[], .command] {
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                ))
                if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
            }
            #expect(opened.count == (flags.isEmpty ? 0 : 1))
        }
        #expect(opened.first == TerminalFileLink("/etc/hosts:12:3", directory: nil))
    }

    @Test func sourceLocationPreservesCoordinatesAndEscapesEditorURLs() throws {
        let model = HeadlessTerminal(onEnd: { _ in })
        model.terminal.feed(text: "Sources/Harf/Harf.swift:42:8: error")
        let link = try #require(model.terminal.link(
            at: .screen(Position(col: 5, row: 0)), mode: .explicitAndImplicit))
        #expect(link == "Sources/Harf/Harf.swift:42:8")
        let target = try #require(TerminalFileLink(link, directory: "/Users/مشروع #1?"))
        #expect(target.suffix == ":42:8")
        for scheme in ["vscode", "cursor"] {
            let url = try #require(target.editorURL(scheme: scheme))
            #expect(url.scheme == scheme && url.host == "file")
            #expect(url.path == "/Users/مشروع #1?/Sources/Harf/Harf.swift:42:8")
            #expect(url.query == nil && url.fragment == nil)
        }
        #expect(TerminalFileLink(link, directory: nil) == nil)
        #expect(TerminalFileLink("~/test.swift:12", directory: nil)?.suffix == ":12")
    }

    @Test func sourceLocationHonorsLiteralNamesAndFilePolicy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.txt:12")
        try Data().write(to: file)
        let literal = try #require(TerminalFileLink("./test.txt:12", directory: folder.path))
        #expect(literal.suffix.isEmpty)
        #expect(literal.file == file.resolvingSymlinksInPath())
        let request = TerminalLinkRequest(link: literal.file.absoluteString, params: [:], isExplicit: false)
        #expect(request.isAllowedByDefaultPolicy())
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        #expect(!request.isAllowedByDefaultPolicy())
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

    @Test func restoredWindowFitsAvailableDisplays() {
        let main = NSRect(x: 0, y: 40, width: 1280, height: 720)
        let left = NSRect(x: -1600, y: 0, width: 1600, height: 900)
        let minimum = NSSize(width: 555, height: 250)
        var session = WorkspaceSession(selected: 0, tabs: [])
        #expect(session.restoredFrame(on: [main], minimum: minimum) == nil)
        session.windowFrame = NSRect(x: -1200, y: 100, width: 800, height: 500)
        #expect(session.restoredFrame(on: [main, left], minimum: minimum) == session.windowFrame)
        #expect(session.restoredFrame(on: [main], minimum: minimum) == NSRect(x: 240, y: 150, width: 800, height: 500))
        session.windowFrame = NSRect(x: -100, y: -30, width: 2000, height: 1100)
        #expect(session.restoredFrame(on: [main], minimum: minimum) == main)
        session.windowFrame = NSRect(x: 1200, y: 710, width: 100, height: 80)
        #expect(session.restoredFrame(on: [main], minimum: minimum) == NSRect(x: 725, y: 510, width: 555, height: 250))
    }

    @Test func invalidSessionCannotIndexMissingPanes() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tab = WorkspaceSession.Tab(title: nil, directories: ["/"], focused: 0, zoomed: false,
                                       root: nil, branch: nil, branchIndex: nil, order: [1])
        let saved = WorkspaceSession(selected: 0, tabs: [tab])
        defaults.set(try JSONEncoder().encode(saved), forKey: WorkspaceSession.key)
        #expect(WorkspaceSession.load(from: defaults) == nil)
    }

    @Test func workspaceMenuReloadsNamesAndRejectsDamagedLayouts() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tab = WorkspaceSession.Tab(directories: ["/"], focused: 0, zoomed: false, order: [0])
        let good = WorkspaceSession(selected: 0, tabs: [tab])
        let bad = WorkspaceSession(selected: 1, tabs: [tab])
        defaults.set(["Valid": try JSONEncoder().encode([good]),
                      "Damaged": try JSONEncoder().encode([good, bad])], forKey: WorkspaceMenu.key)
        var opened = 0
        var alerts = 0
        let manager = WorkspaceMenu(defaults: try #require(UserDefaults(suiteName: suite)),
                                    capture: { _ in [] }, open: { opened += $0.count })
        manager.runAlert = { _ in
            alerts += 1
            return .alertFirstButtonReturn
        }
        let menu = NSMenu()
        manager.install(in: menu)
        let damaged = try #require(menu.item(withTitle: "Damaged")?.submenu)
        try performContextItem("Open in New Windows", in: damaged)
        #expect(opened == 0)
        #expect(alerts == 1)
        let valid = try #require(menu.item(withTitle: "Valid")?.submenu)
        try performContextItem("Open in New Windows", in: valid)
        #expect(opened == 1)
        try performContextItem("Delete…", in: valid)
        #expect(menu.item(withTitle: "Valid") != nil)
    }

    @Test func namedWorkspacesReopenWithoutReplacingLiveWindows() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: WorkspaceSession.preference)
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        var answer = "  مشروع  "
        var confirm = false
        delegate.workspaces.runAlert = { alert in
            if let field = alert.accessoryView as? NSTextField {
                field.stringValue = answer
                return .alertFirstButtonReturn
            }
            return confirm ? .alertSecondButtonReturn : .alertFirstButtonReturn
        }
        let menu = try #require(app.mainMenu?.items.compactMap(\.submenu).first { $0.title == "Workspaces" })
        func saved(_ name: String) throws -> NSMenu {
            try #require(menu.item(withTitle: name)?.submenu)
        }
        let original = try #require(delegate.selectedTab)
        original.customTitle = "Server"
        let pane = try #require(original.focusedPane)
        let pid = pane.process.shellPid
        delegate.addTab(nil)
        try performSplitShortcut(in: try #require(delegate.windows.last?.window), below: true)
        try performMenuItem("File", "New Window")
        delegate.selectedTab?.customTitle = "Client"
        try performMenuItem("Workspaces", "Save All Windows…")
        try performMenuItem("Workspaces", "Save Current Window…") // Cancel replacement.
        try performContextItem("Open in New Windows", in: saved("مشروع"))
        try #require(delegate.windows.count == 4)
        let restored = delegate.windows[2]
        #expect(restored.tabs.count == 2)
        #expect(restored.tabs.first?.customTitle == "Server")
        #expect(restored.tabs.first?.panes.isEmpty == true)
        #expect(restored.selectedTab?.panes.count == 2)
        #expect(delegate.selectedTab?.customTitle == "Client")
        #expect(pane.process.shellPid == pid && pane.process.running)
        answer = "Frontend"
        try performContextItem("Rename…", in: saved("مشروع"))
        #expect(menu.item(withTitle: "مشروع") == nil)
        confirm = true
        try performMenuItem("Workspaces", "Save Current Window…")
        try performContextItem("Open in New Windows", in: saved("Frontend"))
        #expect(delegate.windows.count == 5)
        #expect(delegate.selectedTab?.customTitle == "Client")
        #expect(defaults.object(forKey: WorkspaceSession.key) == nil)
        try performContextItem("Delete…", in: saved("Frontend"))
        #expect(defaults.object(forKey: WorkspaceMenu.key) == nil)
        #expect(delegate.windows.count == 5)
    }

    @Test func draggingTabsPreservesLiveSplitsAndOrder() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        let source = try #require(delegate.windows.first)
        let window = try #require(source.window as? HarfWindow)
        let first = try #require(source.selectedTab)
        source.addTab(nil)
        let moved = try #require(source.selectedTab)
        moved.customTitle = "جلسة"
        try performSplitShortcut(in: window, below: false)
        let pids = moved.panes.map { $0.process.shellPid }
        let focused = moved.focusedPane
        func center(_ tab: TerminalTab) throws -> NSPoint {
            let content = try #require(window.contentView)
            content.layoutSubtreeIfNeeded()
            let button = try #require(buttons(in: content).first {
                $0.tag == tab.number && $0.accessibilityLabel()?.hasPrefix("Close ") == false
            })
            return button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        }
        func drag(_ window: NSWindow, from start: NSPoint, to end: NSPoint, option: Bool = false) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: type == .leftMouseDown ? start : end,
                    modifierFlags: option ? .option : [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
                window.sendEvent(event)
            }
        }
        try drag(window, from: center(moved), to: center(first))
        #expect(source.tabs.first === moved)
        #expect(source.selectedTab === moved)
        try drag(window, from: center(moved), to: NSPoint(x: -20, y: 100))
        try #require(delegate.windows.count == 2)
        let detached = try #require(delegate.windows.last)
        let other = try #require(detached.window as? HarfWindow)
        #expect(source.selectedTab === first)
        #expect(detached.selectedTab === moved)
        #expect(moved.focusedPane === focused)
        #expect(moved.panes.map { $0.process.shellPid } == pids)
        other.setFrameOrigin(NSPoint(x: window.frame.minX, y: window.frame.minY - 120))
        let strip = try #require(other.tabStrip)
        let start = strip.convert(NSPoint(x: 160, y: strip.bounds.midY), to: nil)
        let target = try #require(window.tabStrip)
        let end = target.convert(NSPoint(x: 160, y: target.bounds.midY), to: nil)
        try drag(other, from: start, to: other.convertPoint(fromScreen: window.convertPoint(toScreen: end)), option: true)
        #expect(delegate.windows.count == 1)
        #expect(source.tabs.last === moved)
        #expect(source.selectedTab === moved)
        #expect(moved.panes.allSatisfy { $0.window === window && $0.processDelegate === source })
        #expect(moved.panes.map { $0.process.shellPid } == pids)
        #expect(moved.customTitle == "جلسة")
    }

    @Test func multipleWindowsRouteCommandsAndRestoreIndependently() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        var warnings = 0
        func launch() -> HarfAppDelegate {
            let delegate = HarfAppDelegate(environment: [
                "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
            ], defaults: defaults, runCloseAlert: { _ in
                warnings += 1
                return .alertFirstButtonReturn
            })
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            return delegate
        }
        let quit = Notification(name: NSApplication.willTerminateNotification)
        var delegate = launch()
        defer {
            delegate.applicationWillTerminate(quit)
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        let first = try #require(delegate.windows.first)
        let window = try #require(first.window)
        let pane = try #require(first.selectedTab?.focusedPane)
        first.selectedTab?.customTitle = "Original"
        pane.send(data: Array("cd /private/tmp\r".utf8)[...])
        try await waitUntil { TerminalSessionTitle.workingDirectory(shellPID: pane.process.shellPid) == "/private/tmp" }
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "n", charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45))
        #expect(app.mainMenu?.performKeyEquivalent(with: event) == true)
        try #require(delegate.windows.count == 2)
        let second = try #require(delegate.windows.last)
        let other = try #require(second.window)
        let otherPane = try #require(second.selectedTab?.focusedPane)
        try await waitUntil { TerminalSessionTitle.workingDirectory(shellPID: otherPane.process.shellPid) == "/private/tmp" }
        #expect(other !== window && otherPane.process.shellPid != pane.process.shellPid)
        second.selectedTab?.customTitle = "Second"
        try performSplitShortcut(in: other, below: false)
        #expect(first.selectedTab?.panes.count == 1)
        #expect(second.selectedTab?.panes.count == 2)
        window.makeKeyAndOrderFront(nil)
        first.windowDidBecomeMain(Notification(name: NSWindow.didBecomeMainNotification, object: window))
        try await waitUntil { delegate.windows.last === first }
        try performMenuItem("File", "New Tab")
        #expect(first.tabs.count == 2 && second.tabs.count == 1)
        first.selectedTab?.customTitle = "Front"
        try performMenuItem("View", "Zoom Out")
        #expect(pane.font.pointSize == 13 && otherPane.font.pointSize == 13)
        otherPane.send(data: Array("sleep 1\r".utf8)[...])
        try await waitUntil { TerminalSessionTitle.hasRunningCommand(shellPID: otherPane.process.shellPid) }
        #expect(delegate.applicationShouldTerminate(app) == .terminateCancel)
        #expect(warnings == 1)
        #expect(!second.windowShouldClose(other))
        #expect(warnings == 2 && delegate.windows.count == 2)
        try await waitUntil { !TerminalSessionTitle.hasRunningCommand(shellPID: otherPane.process.shellPid) }
        delegate.applicationWillTerminate(quit)
        #expect(WorkspaceSession.loadAll(from: defaults).count == 2)
        delegate = launch()
        try #require(delegate.windows.count == 2)
        let restored = delegate.windows[0]
        #expect(restored.selectedTab?.customTitle == "Second")
        #expect(restored.selectedTab?.panes.count == 2)
        #expect(delegate.selectedTab?.customTitle == "Front")
        #expect(delegate.tabs.first?.customTitle == "Original")
        #expect(delegate.tabs.first?.panes.isEmpty == true)
        let surviving = try #require(restored.selectedTab?.focusedPane)
        let closing = try #require(delegate.selectedTab?.focusedPane)
        try await waitUntil { closing.command.atPrompt }
        try performMenuItem("File", "Close Pane or Tab")
        #expect(delegate.windows.count == 2 && delegate.tabs.count == 1)
        let last = try #require(delegate.selectedTab?.focusedPane)
        try await waitUntil { last.command.atPrompt }
        try performMenuItem("File", "Close Pane or Tab")
        try await waitUntil { delegate.windows.count == 1 }
        #expect(surviving.process.running)
        #expect(delegate.windows.last === restored)
        try performMenuItem("File", "New Tab")
        #expect(restored.tabs.count == 2)
        restored.window?.close()
        #expect(delegate.windows.isEmpty)
        delegate.applicationWillTerminate(quit)
        #expect(WorkspaceSession.loadAll(from: defaults).count == 1)
        #expect(WorkspaceSession.load(from: defaults)?.tabs.count == 2)
    }

    @Test func sessionRestoresNestedLayoutAndLoadsBackgroundTabsOnDemand() async throws {
        let app = NSApplication.shared
        let menu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); app.mainMenu = menu }
        func launch() -> HarfAppDelegate {
            let delegate = HarfAppDelegate(environment: [
                "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
            ], defaults: defaults)
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            return delegate
        }
        func quit(_ delegate: HarfAppDelegate) {
            delegate.selectedTab?.split.window?.orderOut(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }
        let first = launch()
        let tab = try #require(first.selectedTab)
        let window = try #require(tab.split.window)
        window.setFrame(NSRect(x: 65, y: 90, width: 760, height: 450), display: true)
        let originalFrame = window.frame
        tab.customTitle = "مشروع"
        try performSplitShortcut(in: window, below: false)
        try performMenuItem("Terminal", "Focus Next Pane")
        try performSplitShortcut(in: window, below: true)
        let branch = try #require(tab.split.arrangedSubviews.first as? HarfSplitView)
        tab.split.setPosition(320, ofDividerAt: 0)
        branch.setPosition(160, ofDividerAt: 0)
        let pane = try #require(tab.focusedPane)
        pane.send(data: Array("cd /private/tmp\r".utf8)[...])
        try await waitUntil { TerminalSessionTitle.workingDirectory(shellPID: pane.process.shellPid) == "/private/tmp" }
        try performMenuItem("Terminal", "Zoom Pane")
        first.addTab(nil)
        first.selectedTab?.customTitle = "Later"
        try performMenuItem("Terminal", "Previous Tab")
        let before = tab.snapshot()
        quit(first)

        let second = launch()
        #expect(second.tabs.count == 2)
        #expect(second.tabs.last?.panes.isEmpty == true)
        let restored = try #require(second.selectedTab)
        #expect(restored.split.window?.frame == originalFrame)
        #expect(restored.customTitle == "مشروع")
        #expect(restored.isZoomed)
        #expect(restored.focusedPane === restored.panes.last)
        let current = try #require(restored.focusedPane)
        try await waitUntil { TerminalSessionTitle.workingDirectory(shellPID: current.process.shellPid) == "/private/tmp" }
        let after = restored.snapshot()
        #expect(after.order == before.order)
        #expect(after.root?.vertical == true)
        #expect(after.branch?.vertical == false)
        #expect(abs((after.root?.fraction ?? 0) - (before.root?.fraction ?? 1)) < 0.01)
        #expect(abs((after.branch?.fraction ?? 0) - (before.branch?.fraction ?? 1)) < 0.01)
        quit(second)

        var saved = try #require(WorkspaceSession.load(from: defaults))
        saved.tabs[1].directories = ["/private/tmp/" + UUID().uuidString]
        defaults.set(try JSONEncoder().encode(saved), forKey: WorkspaceSession.key)
        let third = launch()
        defer { quit(third) }
        try performMenuItem("Terminal", "Next Tab")
        #expect(third.selectedTab?.customTitle == "Later")
        let fallback = try #require(third.selectedTab?.focusedPane)
        try await waitUntil {
            TerminalSessionTitle.workingDirectory(shellPID: fallback.process.shellPid)
                == FileManager.default.homeDirectoryForCurrentUser.path
        }
        try performMenuItem("Harf", "Restore Session on Launch")
        #expect(!WorkspaceSession.enabled(in: defaults))
        #expect(defaults.data(forKey: WorkspaceSession.key) == nil)
    }

    @Test func tabsAndSplitKeepTheirOwnPTYAndFocus() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        var closeWarnings: [String] = []
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults, runCloseAlert: { alert in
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
        try await waitUntil { firstPane.idleTitle == directory && secondPane.idleTitle == directory }
        #expect(second !== first)
        #expect(first.split.window == nil)
        #expect(firstPane.process.running)

        firstPane.send(data: Array("printf 'background-activity\\n'\r".utf8)[...])
        try await waitUntil { first.hasUnreadOutput }
        try performMenuItem("Terminal", "Previous Tab")
        #expect(delegate.selectedTab === first)
        #expect(!first.hasUnreadOutput)
        #expect(window.firstResponder === firstPane)

        try await waitUntil { firstPane.semanticCommandOutputRows() != nil }
        try await waitUntil { firstPane.marks.visible.last?.code == 0 }
        #expect(firstPane.marks.bounds.width == CommandMarks.width)
        #expect(firstPane.caretFrame.height > 0)
        #expect(secondPane.marks.visible.isEmpty)
        window.contentView?.layoutSubtreeIfNeeded()
        let sessionStatus = try #require(delegate.windows.last?.sessionStatus)
        #expect(!sessionStatus.isHiddenOrHasHiddenAncestor)
        #expect(sessionStatus.stringValue.contains("✓"))
        #expect(sessionStatus.frame.width >= sessionStatus.intrinsicContentSize.width)
        try await waitUntil { firstPane.monitor.history.first?.text.contains("background-activity") == true }
        #expect(secondPane.monitor.history.isEmpty)
        try performMenuItem("Terminal", "Command History…")
        let sheet = try #require(window.attachedSheet)
        let content = try #require(sheet.contentView)
        let search = try #require(content.subviews.compactMap { $0 as? NSSearchField }.first)
        let tables = content.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }
        let table = try #require(tables.first)
        content.layoutSubtreeIfNeeded()
        #expect(table.rect(ofColumn: 1).maxX <= table.visibleRect.maxX + 1)
        #expect(table.rect(ofColumn: 1).width >= 140)
        search.stringValue = "BACKGROUND"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: search)
        #expect(table.numberOfRows == 1)
        let cancel = try #require(buttons(in: content).first { $0.title == "Cancel" })
        cancel.performClick(nil)
        try await waitUntil { window.attachedSheet == nil }
        try performMenuItem("Terminal", "Previous Command")
        #expect(firstPane.getSelection()?.contains("background-activity") == true)
        #expect(secondPane.getSelection() == nil)
        try performMenuItem("Terminal", "Next Command")
        #expect(firstPane.getSelection() == nil)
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
            #expect(newPane.frame.width + CommandMarks.width == first.view.bounds.width)
            #expect(newPane.frame.height > 0)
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
            try await waitUntil { first.sessionTitle == "sleep" && newPane.command.summary == "Running" }
            try performMenuItem("File", "Close Pane or Tab")
            #expect(!delegate.confirmUpdateRelaunch())
            #expect(closeWarnings == ["A command is still running", "A command is still running"])
            #expect(first.panes.count == 2)
            #expect(newPane.process.running)
            newPane.send(data: [3][...])
            try await waitUntil { !TerminalSessionTitle.hasRunningCommand(shellPID: childPID) }
            try await waitUntil { first.sessionTitle == directory && newPane.idleTitle == directory }
            newPane.send(data: Array("sleep 20 &\r".utf8)[...])
            try await waitUntil { TerminalSessionTitle.hasRunningCommand(shellPID: childPID) }
            newPane.send(data: Array("kill $!\r".utf8)[...])
            try await waitUntil { !TerminalSessionTitle.hasRunningCommand(shellPID: childPID) }

            newPane.feed(text: "\r\nاختبار Harf للبحث\r\n")
            try performMenuItem("Edit", "Find…")
            let bar = try #require(newPane.subviews.compactMap { $0 as? HarfFindBar }.first)
            let status = try #require(bar.subviews.compactMap { $0 as? NSTextField }.first)
            bar.setFindStatus(.notFound)
            newPane.layoutSubtreeIfNeeded()
            #expect(!status.isHidden && status.stringValue == "No matches")
            #expect(status.bounds.height > 0)
            bar.setFindStatus(.found)
            #expect(status.isHidden)
            #expect(newPane.findNext("اختبار"))
            #expect(newPane.getSelection() == "اختبار")

            if MTLCreateSystemDefaultDevice() != nil {
                try performMenuItem("Terminal", "Metal Renderer (Experimental)")
                #expect(newPane.isUsingMetalRenderer)
                #expect(TerminalPreferences.load(from: defaults).metal)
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

    @Test func windowControlsStayCenteredInTabStrip() throws {
        _ = NSApplication.shared
        let window = HarfWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 520),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let content = try #require(window.contentView)
        let strip = HarfTabStrip(frame: NSRect(x: 0, y: content.bounds.height - 36, width: 840, height: 36))
        strip.autoresizingMask = [.width, .minYMargin]
        content.addSubview(strip)
        for width in [840, 720] {
            window.setContentSize(NSSize(width: width, height: 520))
            window.displayIfNeeded()
            content.layoutSubtreeIfNeeded()
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                let button = try #require(window.standardWindowButton(type))
                let rect = button.convert(button.bounds, to: strip)
                #expect(rect.midY == strip.bounds.midY)
            }
        }
    }

    @Test func numberedShortcutsAndContextMenusUseTheIntendedTab() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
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
        for title in ["Copy", "Paste", "Find…", "Previous Command", "Next Command", "Copy Latest Output", "Command History…", "New Tab", "Split Right", "Split Below", "Close Pane"] {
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

    @Test func rendererAndTerminalDefaultsSurviveRelaunch() throws {
        let app = NSApplication.shared
        let menu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); app.mainMenu = menu }
        #expect(TerminalPreferences.load(from: defaults) == TerminalPreferences())
        let metal = MTLCreateSystemDefaultDevice() != nil
        let settings = TerminalPreferences(cursor: .steadyBar, scrollback: 0, metal: metal, opacity: 80, blur: true)
        settings.save(to: defaults)
        #expect(TerminalPreferences.load(from: defaults) == settings)
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.selectedTab?.split.window?.orderOut(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }
        let pane = try #require(delegate.selectedTab?.focusedPane)
        #expect(pane.isUsingMetalRenderer == metal)
        let alpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.8
        #expect(abs(pane.backgroundOpacity - alpha) < 0.001)
        #expect(pane.terminalStateSnapshot().cursorStyle == .steadyBar)
        pane.feed(text: String(repeating: "test\r\n", count: 100))
        let state = try #require(pane.terminalContentSnapshot(region: .rows(0..<0)))
        #expect(state.liveTopRow == state.capturedRange.lowerBound)
        if metal {
            try performMenuItem("Terminal", "Metal Renderer (Experimental)")
            #expect(!pane.isUsingMetalRenderer)
            #expect(!TerminalPreferences.load(from: defaults).metal)
            #expect(abs(pane.backgroundOpacity - alpha) < 0.001)
        }
    }

    @Test func scrollbackChangesKeepTheLiveScreen() throws {
        _ = NSApplication.shared
        let pane = makeTerminal(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        let limited = TerminalPreferences(cursor: .steadyUnderline, scrollback: 500)
        let disabled = TerminalPreferences(scrollback: 0)
        func historyRows() throws -> Int {
            let state = try #require(pane.terminalContentSnapshot(region: .rows(0..<0)))
            return state.liveTopRow - state.capturedRange.lowerBound
        }
        pane.feed(text: String(repeating: "line\r\n", count: 650) + "last")
        #expect(try historyRows() > 500)
        let live = pane.terminalStateSnapshot().visibleRows.map(\.text)
        pane.updatePreferences(from: .init(), to: limited)
        #expect(try historyRows() == 500)
        #expect(pane.terminalStateSnapshot().visibleRows.map(\.text) == live)
        pane.updatePreferences(from: limited, to: disabled)
        #expect(try historyRows() == 0)
        #expect(pane.terminalStateSnapshot().visibleRows.map(\.text) == live)
        pane.updatePreferences(from: disabled, to: limited)
        pane.feed(text: String(repeating: "more\r\n", count: 20))
        #expect(try historyRows() > 0)
    }

    @Test func keyboardShortcutsRecordApplyAndReset() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.selectedTab?.split.window?.orderOut(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        let pane = try #require(delegate.selectedTab?.focusedPane)
        let window = try #require(pane.window)
        func key(_ value: String) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: 40))
        }
        try performMenuItem("Harf", "Keyboard Shortcuts…")
        let panel = try #require(window.attachedSheet)
        let root = try #require(panel.contentView)
        root.layoutSubtreeIfNeeded()
        let controls = buttons(in: root)
        let split = try #require(controls.first { $0.accessibilityLabel() == "Split Right" })
        #expect(!descendants(of: root).contains { $0 is TerminalView })
        #expect(split.visibleRect.height > 0)
        #expect(try #require(controls.first { $0.accessibilityLabel() == "New Tab" }).visibleRect.height > 0)
        let tab = try #require(controls.first { $0.accessibilityLabel() == "New Tab" })
        let apply = try #require(controls.first { $0.title == "Apply" })
        #expect(root.bounds.contains(apply.convert(apply.bounds, to: root)))
        split.performClick(nil)
        panel.sendEvent(try key("t"))
        #expect(split.title == "Press keys…")
        panel.sendEvent(try key("k"))
        #expect(split.title == "⌘K")
        tab.performClick(nil)
        panel.sendEvent(try key("d"))
        try selectSettings("General", in: root)
        try selectSettings("Shortcuts", in: root)
        #expect(tab.title == "⌘D")
        #expect(KeyboardShortcuts.load(from: defaults)[.newTab].key == "t")
        apply.performClick(nil)
        try await waitUntil { window.attachedSheet == nil && KeyboardShortcuts.load(from: defaults)[.newTab].key == "d" }
        let splitKey = try key("k")
        #expect(window.performKeyEquivalent(with: splitKey))
        #expect(delegate.selectedTab?.panes.count == 2)
        let tabKey = try key("d")
        #expect(app.mainMenu?.performKeyEquivalent(with: tabKey) == true)
        #expect(delegate.tabs.count == 2)
        try performMenuItem("Harf", "Keyboard Shortcuts…")
        let resetButtons = buttons(in: try #require(window.attachedSheet?.contentView))
        try #require(resetButtons.first { $0.title == "Restore Defaults" }).performClick(nil)
        try #require(resetButtons.first { $0.title == "Apply" }).performClick(nil)
        try await waitUntil { window.attachedSheet == nil && KeyboardShortcuts.load(from: defaults)[.newTab].key == "t" }
        try performSplitShortcut(in: window, below: false)
    }

    @Test func liveConfigWatchesCreationReplacementAndRemoval() async throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config/harf/harf.toml")
        var saves: [String] = []
        var watcher: ConfigurationWatcher? = ConfigurationWatcher(url: url) { result in
            saves.append((try? result.get()) ?? "error")
        }
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("first".utf8).write(to: url)
        try await waitUntil { saves == ["first"] }
        for value in ["a", "b", "final"] {
            try Data(value.utf8).write(to: url, options: .atomic)
        }
        try await waitUntil { saves == ["first", "final"] }
        try Data("in-place".utf8).write(to: url)
        try await waitUntil { saves.last == "in-place" }
        try files.removeItem(at: url)
        try await waitUntil { saves.last == "" }
        try Data("recreated".utf8).write(to: url, options: .atomic)
        try await waitUntil { saves.last == "recreated" }
        try Data("ignored".utf8).write(to: url.deletingLastPathComponent().appendingPathComponent("unrelated"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(saves == ["first", "final", "in-place", "", "recreated"])
        watcher?.schedule()
        watcher = nil
        try Data("stopped".utf8).write(to: url)
        try await Task.sleep(for: .milliseconds(500))
        #expect(saves.last == "recreated")
    }

    @Test func liveConfigKeepsLastGoodSettingsAndDefersEdits() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".toml")
        try Data("font.size = 15".utf8).write(to: url)
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults, configurationURL: url)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            try? FileManager.default.removeItem(at: url)
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        let first = try #require(delegate.windows.first)
        let pane = try #require(first.selectedTab?.focusedPane)
        let pid = pane.process.shellPid
        try performMenuItem("File", "New Window")
        let other = try #require(delegate.selectedTab?.focusedPane)
        let window = try #require(other.window)
        try Data("font.size = 20\nwindow.opacity =".utf8).write(to: url, options: .atomic)
        try await waitUntil { delegate.configurationError != nil }
        #expect(first.sessionStatus.stringValue.contains("⚠"))
        #expect(pane.font.pointSize == 15 && other.font.pointSize == 15)
        #expect(window.attachedSheet == nil)
        try Data("font.size = 19".utf8).write(to: url, options: .atomic)
        try await waitUntil { pane.font.pointSize == 19 && other.font.pointSize == 19 }
        #expect(delegate.configurationError == nil)
        #expect(!first.sessionStatus.stringValue.contains("⚠"))
        try performMenuItem("Harf", "Settings…")
        let root = try #require(window.attachedSheet?.contentView)
        try Data("font.size = 21".utf8).write(to: url)
        try await Task.sleep(for: .milliseconds(650))
        #expect(pane.font.pointSize == 19)
        try #require(buttons(in: root).first { $0.title == "Cancel" }).performClick(nil)
        try await waitUntil { pane.font.pointSize == 21 }
        try performMenuItem("Harf", "Live Config Reload")
        #expect(!defaults.bool(forKey: "liveConfigReload"))
        try Data("font.size = 22".utf8).write(to: url)
        try await Task.sleep(for: .milliseconds(550))
        #expect(pane.font.pointSize == 21)
        try performMenuItem("Harf", "Reload Configuration")
        #expect(pane.font.pointSize == 22)
        try Data("font.size = 23".utf8).write(to: url)
        try performMenuItem("Harf", "Live Config Reload")
        try await waitUntil { pane.font.pointSize == 23 }
        try FileManager.default.removeItem(at: url)
        try await waitUntil { pane.font.pointSize == 14 && other.font.pointSize == 14 }
        #expect(pane.process.running && pane.process.shellPid == pid)
    }

    @Test func tomlValidatesSettingsAndRejectsTypos() throws {
        _ = NSApplication.shared
        let parsed = try HarfConfiguration.parse("""
        # إعدادات حرف
        [font]
        family = 'Menlo'
        arabic_family = "Geeza Pro"
        size = 15
        line_height = 1.2
        [window]
        opacity = 0.95
        padding = 12
        blur = true
        [terminal]
        scrollback = 10_000
        cursor = "steadyBar"
        renderer = "auto"
        [arabic]
        direction = "rtl"
        bidi = true
        shaping = true
        """)
        let fonts = parsed.fonts(over: .init())
        #expect(fonts.primary != nil && fonts.arabic != nil)
        #expect(fonts.height == 120 && fonts.size == 15)
        let prefs = parsed.preferences(over: .init(metal: true))
        #expect(prefs == TerminalPreferences(cursor: .steadyBar, scrollback: 10000, opacity: 95, blur: true))
        #expect(parsed.direction.presentationMode == .implicitRightToLeft)
        #expect(parsed.padding == 12)
        for invalid in ["[unknown]", "font.sze = 14", "font.size = 0", "font.size = '18'",
                        "font.size = 15\nfont.size = 16", "[terminal", "window.blur = 1",
                        "window.opacity = nan", "window.opacity = 0.58", "terminal.renderer = 'gpu'",
                        "font.family = 'HarfMissingFamily123'", "arabic.direction = 'typo'",
                        "terminal.scrollback = -1", "terminal.cursor = 'unknown'", "window.padding = 49"] {
            #expect(throws: (any Error).self) { try HarfConfiguration.parse(invalid) }
        }
    }

    @Test func tomlTemplateAndBoundedFileRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = HarfConfiguration.location(environment: ["XDG_CONFIG_HOME": dir.path])
        #expect(url.path == dir.path + "/harf/harf.toml")
        #expect(try HarfConfiguration.read(at: url).keys.isEmpty)
        try HarfConfiguration.createIfMissing(at: url)
        #expect(try HarfConfiguration.read(at: url).keys.isEmpty)
        try Data("font.size = 20".utf8).write(to: url)
        try HarfConfiguration.createIfMissing(at: url)
        #expect(try HarfConfiguration.read(at: url).fonts(over: .init()).size == 20)
        for data in [Data([0xff]), Data(repeating: 32, count: 65537)] {
            try data.write(to: url)
            #expect(throws: (any Error).self) { try HarfConfiguration.read(at: url) }
        }
    }

    @Test func tomlReloadPreservesGUIAndLivePanes() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".toml")
        defer {
            try? FileManager.default.removeItem(at: url)
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        defaults.set(try JSONEncoder().encode(TerminalFonts(size: 16)), forKey: TerminalFonts.key)
        TerminalPreferences(cursor: .steadyUnderline).save(to: defaults)
        try Data("font.size = 18\nterminal.cursor = 'steadyBar'\nwindow.padding = 12".utf8).write(to: url)
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults, configurationURL: url)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }
        let pane = try #require(delegate.selectedTab?.focusedPane)
        let window = try #require(pane.window)
        let pid = pane.process.shellPid
        #expect(pane.font.pointSize == 18)
        #expect(pane.terminalStateSnapshot().cursorStyle == .steadyBar)
        #expect(delegate.selectedTab?.view.superview?.frame.minX == 12)
        try performMenuItem("Harf", "Settings…")
        let root = try #require(window.attachedSheet?.contentView)
        func picker(_ name: String) throws -> NSPopUpButton {
            try #require(descendants(of: root).compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == name })
        }
        try selectSettings("Appearance", in: root)
        #expect(try !picker("Font size").isEnabled)
        try picker("Line height").selectItem(withTitle: "120%")
        try selectSettings("Terminal", in: root)
        #expect(try !picker("Cursor").isEnabled)
        try picker("Scrollback").selectItem(at: 1)
        try #require(buttons(in: root).first { $0.title == "Apply" }).performClick(nil)
        try await waitUntil { window.attachedSheet == nil && pane.lineSpacing == 1.2 }
        #expect(TerminalFonts.load(from: defaults) == TerminalFonts(size: 16, height: 120))
        #expect(TerminalPreferences.load(from: defaults) == TerminalPreferences(cursor: .steadyUnderline, scrollback: 500))
        try performMenuItem("File", "New Window")
        let other = try #require(delegate.selectedTab?.focusedPane)
        #expect(other.font.pointSize == 18)
        try Data("font.size = 20\nwindow.padding = -1".utf8).write(to: url)
        #expect(throws: (any Error).self) { try delegate.reloadConfiguration() }
        #expect(pane.font.pointSize == 18 && other.font.pointSize == 18)
        try Data("font.size = 20\narabic.bidi = false".utf8).write(to: url)
        try performMenuItem("Harf", "Reload Configuration")
        #expect(pane.font.pointSize == 20 && other.font.pointSize == 20)
        #expect(pane.bidiHostPolicy == .legacyLeftToRight)
        #expect(pane.terminalStateSnapshot().cursorStyle == .steadyUnderline)
        try FileManager.default.removeItem(at: url)
        try delegate.reloadConfiguration()
        #expect(pane.font.pointSize == 16 && other.font.pointSize == 16)
        #expect(pane.process.shellPid == pid && pane.process.running)
        #expect(pane.bidiHostPolicy == .respectTerminal)
    }

    @Test func quickTerminalHotKeyRoutesAndUnregisters() throws {
        let app = NSApplication.shared
        let previousDelegate = app.delegate
        let previousMenu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let key = QuickHotKey()
        defer {
            key.stop()
            app.delegate = previousDelegate
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        app.delegate = delegate
        // A running copy of Harf or another app may already own a shortcut.
        let available = QuickShortcut.allCases.filter { $0 != .off && key.register($0) }
        guard !available.isEmpty else {
            print("Quick Terminal hot key test skipped because all three combinations are in use.")
            return
        }
        var event: EventRef?
        try #require(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                 0, 0, &event) == noErr)
        defer { ReleaseEvent(event) }
        var id = EventHotKeyID(signature: 0x48617266, id: 1)
        try #require(SetEventParameter(event, EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id) == noErr)
        #expect(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr)
        let window = try #require(delegate.quickWindow?.window)
        #expect(window.isVisible)
        #expect(key.register(.off))
        _ = SendEventToEventTarget(event, GetApplicationEventTarget())
        #expect(window.isVisible)
    }

    @Test func quickTerminalKeepsLivePanesAndStaysOutOfRestore() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        let regular = try #require(delegate.windows.first)
        let original = try #require(regular.selectedTab)
        original.customTitle = "Main project"
        #expect(delegate.quickWindow == nil)
        try performMenuItem("View", "Toggle Quick Terminal")
        let quick = try #require(delegate.quickWindow)
        let window = try #require(quick.window)
        #expect(window.isVisible && window.level == .floating)
        #expect(window.collectionBehavior.contains(.canJoinAllSpaces))
        let tab = try #require(quick.selectedTab)
        try performSplitShortcut(in: window, below: false)
        let pids = tab.panes.map { $0.process.shellPid }
        #expect(pids.count == 2)
        delegate.toggleQuickTerminal()
        #expect(!window.isVisible)
        #expect(delegate.windows.last === regular)
        try performMenuItem("View", "Toggle Quick Terminal")
        #expect(delegate.windows.count == 2)
        #expect(delegate.quickWindow === quick && quick.selectedTab === tab)
        #expect(window.isVisible)
        #expect(tab.panes.map { $0.process.shellPid } == pids)
        #expect(tab.panes.allSatisfy { $0.process.running })
        try performMenuItem("Harf", "Settings…")
        let root = try #require(window.attachedSheet?.contentView)
        let picker = try #require(descendants(of: root).compactMap { $0 as? NSPopUpButton }.first {
            $0.accessibilityLabel() == "Quick Terminal shortcut"
        })
        #expect(picker.titleOfSelectedItem == "⌃⌥Space")
        picker.selectItem(withTitle: "Off")
        delegate.toggleQuickTerminal()
        #expect(window.isVisible)
        try #require(buttons(in: root).first { $0.title == "Apply" }).performClick(nil)
        try await waitUntil { window.attachedSheet == nil && QuickShortcut.load(from: defaults) == .off }
        delegate.toggleQuickTerminal()
        let main = try #require(regular.window)
        main.close()
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(app))
        let saved = WorkspaceSession.loadAll(from: defaults)
        #expect(saved.count == 1 && saved.first?.tabs.first?.title == "Main project")
        #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        #expect(window.isVisible)
        window.close()
        #expect(delegate.quickWindow == nil)
        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(app))
    }

    @Test func quickTerminalUsesTopOfVisibleScreen() {
        let bounds = NSRect(x: -1600, y: 45, width: 1600, height: 1000)
        let frame = QuickTerminal.frame(in: bounds)
        #expect(frame == NSRect(x: -1600, y: 595, width: 1600, height: 450))
    }

    @Test func commandPaletteSearchesArabicAndDispatchesAfterDismissal() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: WorkspaceSession.preference)
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        let window = try #require(delegate.windows.last?.window)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "P",
            charactersIgnoringModifiers: "P", isARepeat: false, keyCode: 35))
        func openPalette() throws -> (NSSearchField, NSTableView, NSButton) {
            try #require(app.mainMenu?.performKeyEquivalent(with: event) == true)
            let content = try #require(window.attachedSheet?.contentView)
            content.layoutSubtreeIfNeeded()
            let search = try #require(content.subviews.compactMap { $0 as? NSSearchField }.first)
            let tables = content.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }
            let table = try #require(tables.first)
            let run = try #require(buttons(in: content).first { $0.title == "Run" })
            return (search, table, run)
        }
        func type(_ query: String, in field: NSSearchField) {
            field.stringValue = query
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        }
        let (settings, settingsTable, show) = try openPalette()
        type("إعدادات", in: settings)
        try #require(settingsTable.numberOfRows == 1)
        show.performClick(nil)
        try await waitUntil { window.attachedSheet is TerminalSettingsPanel }
        let root = try #require(window.attachedSheet?.contentView)
        try #require(buttons(in: root).first { $0.title == "Cancel" }).performClick(nil)
        try await waitUntil { window.attachedSheet == nil }
        let (search, table, run) = try openPalette()
        type("Zoom Pane", in: search)
        #expect(table.numberOfRows == 0)
        #expect(!run.isEnabled)
        type("يمين تقسيم", in: search)
        try #require(table.numberOfRows == 1)
        #expect(table.selectedRow == 0)
        run.performClick(nil)
        try await waitUntil { window.attachedSheet == nil && delegate.selectedTab?.panes.count == 2 }
        delegate.workspaces.runAlert = { alert in
            (alert.accessoryView as? NSTextField)?.stringValue = "مشروعي"
            return .alertFirstButtonReturn
        }
        try performMenuItem("Workspaces", "Save Current Window…")
        let (next, results, open) = try openPalette()
        type("مشروعي OPEN", in: next)
        try #require(results.numberOfRows == 1)
        open.performClick(nil)
        try await waitUntil { delegate.windows.count == 2 }
        #expect(delegate.selectedTab?.panes.count == 2)
    }

    @Test func paletteShortcutKeepsExistingUserAssignment() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previous = KeyBinding("p", [.command, .shift])
        defaults.set(try JSONEncoder().encode(["history": previous]), forKey: "shortcuts.v1")
        let loaded = KeyboardShortcuts.load(from: defaults)
        #expect(loaded[.history] == previous)
        #expect(loaded[.palette] == KeyBinding("p", [.command, .option]))
    }

    @Test func legacyNewWindowShortcutKeepsUserBinding() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(["history": KeyBinding("n")]), forKey: "shortcuts.v1")
        let loaded = KeyboardShortcuts.load(from: defaults)
        #expect(loaded[.history] == KeyBinding("n"))
        #expect(loaded[.newWindow] == KeyBinding("n", [.command, .shift]))
    }

    @Test func keyboardShortcutsProtectShellAndReservedKeys() {
        var shortcuts = KeyboardShortcuts()
        for key in [KeyBinding("r", .control), KeyBinding("x", []), KeyBinding("q"), KeyBinding("n"), KeyBinding("1"),
                    KeyBinding("c"), KeyBinding("="), KeyBinding("d")] {
            #expect(shortcuts.assign(key, to: .history) != nil)
        }
        #expect(shortcuts[.history] == ShortcutAction.history.definition.binding)
    }

    private func selectSettings(_ title: String, in root: NSView) throws {
        let sections = try #require(descendants(of: root).compactMap { $0 as? NSSegmentedControl }.first)
        let index = try #require((0..<sections.segmentCount).first { sections.label(forSegment: $0) == title })
        sections.selectedSegment = index
        #expect(sections.sendAction(sections.action, to: sections.target))
        root.layoutSubtreeIfNeeded()
    }

    @Test func settingsCancelDiscardsAllSections() async throws {
        _ = NSApplication.shared
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 550),
                              styleMask: [.titled], backing: .buffered, defer: false)
        parent.makeKeyAndOrderFront(nil)
        defer { parent.orderOut(nil) }
        let panel = TerminalSettingsPanel(values: .init(fonts: .init(), preferences: .init(),
            restoreSession: true, notifications: false, updates: true, shortcuts: .init()))
        panel.present(from: parent, section: .general) { _ in Issue.record("Cancel applied settings") }
        let root = try #require(panel.contentView)
        let restore = try #require(buttons(in: root).first { $0.title == "Restore Session on Launch" })
        restore.performClick(nil)
        try selectSettings("Appearance", in: root)
        let size = try #require(descendants(of: root).compactMap { $0 as? NSPopUpButton }.first {
            $0.accessibilityLabel() == "Font size"
        })
        size.selectItem(withTitle: "20 pt")
        try selectSettings("General", in: root)
        #expect(restore.state == .off)
        try #require(buttons(in: root).first { $0.title == "Cancel" }).performClick(nil)
        try await waitUntil { parent.attachedSheet == nil }
    }

    @Test func fontSettingsPreviewApplyAndZoom() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.selectedTab?.split.window?.orderOut(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = previousMenu
        }
        let pane = try #require(delegate.selectedTab?.focusedPane)
        let window = try #require(pane.window)
        let pid = pane.process.shellPid
        try performMenuItem("Harf", "Settings…")
        let sheet = try #require(window.attachedSheet)
        let root = try #require(sheet.contentView)
        root.layoutSubtreeIfNeeded()
        #expect(buttons(in: root).contains { $0.title == "Restore Session on Launch" })
        #expect(!descendants(of: root).contains { $0 is TerminalView })
        func picker(_ title: String) throws -> NSPopUpButton {
            try #require(descendants(of: root).compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == title })
        }
        try selectSettings("Terminal", in: root)
        let controls = descendants(of: root)
        let cursor = try picker("Cursor")
        let limit = try picker("Scrollback")
        let renderer = try picker("Renderer")
        #expect(renderer.titleOfSelectedItem == "Core Graphics")
        cursor.selectItem(withTitle: "Blinking Bar")
        limit.selectItem(at: 1)
        #expect(limit.sendAction(limit.action, to: limit.target))
        #expect(controls.contains { ($0 as? NSTextField)?.stringValue.contains("discards older") == true })
        for control in [cursor, limit, renderer] {
            #expect(root.bounds.contains(control.convert(control.bounds, to: root)))
        }
        try selectSettings("Appearance", in: root)
        let primary = try picker("Programming font")
        let arabic = try picker("Arabic fallback")
        let size = try picker("Font size")
        let height = try picker("Line height")
        let preview = try #require(descendants(of: root).compactMap { $0 as? TerminalView }.first)
        let apply = try #require(buttons(in: root).first { $0.title == "Apply" })
        for control in [primary, arabic, size, height, preview, apply] as [NSView] {
            #expect(root.bounds.contains(control.convert(control.bounds, to: root)))
        }
        #expect(primary.numberOfItems > 1)
        #expect(arabic.numberOfItems > 1)
        primary.selectItem(withTitle: "Menlo")
        arabic.selectItem(at: 1)
        size.selectItem(withTitle: "18 pt")
        height.selectItem(withTitle: "120%")
        #expect(size.sendAction(size.action, to: size.target))
        #expect(preview.font.pointSize == 18)
        #expect(preview.lineSpacing == 1.2)
        try selectSettings("Terminal", in: root)
        #expect(try picker("Cursor").titleOfSelectedItem == "Blinking Bar")
        try selectSettings("Appearance", in: root)
        #expect(try picker("Font size").titleOfSelectedItem == "18 pt")
        #expect(descendants(of: root).contains { $0 === preview })
        #expect(pane.font.pointSize == 14)
        apply.performClick(nil)
        try await waitUntil { window.attachedSheet == nil && pane.font.pointSize == 18 }
        #expect(TerminalPreferences.load(from: defaults) == TerminalPreferences(cursor: .blinkBar, scrollback: 500))
        #expect(pane.terminalStateSnapshot().cursorStyle == .blinkBar)
        let saved = TerminalFonts.load(from: defaults)
        #expect(saved.primary != nil)
        #expect(saved.arabic != nil)
        #expect(pane.font.fontName == saved.primary)
        #expect(pane.fallbackFonts.first?.fontName == saved.arabic)
        #expect(pane.lineSpacing == 1.2)
        let plus = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "+",
            charactersIgnoringModifiers: "+", isARepeat: false, keyCode: 24
        ))
        #expect(app.mainMenu?.performKeyEquivalent(with: plus) == true)
        #expect(pane.font.pointSize == 19)
        delegate.addTab(nil)
        let next = try #require(delegate.selectedTab?.focusedPane)
        #expect(next.font.pointSize == 19)
        #expect(next.terminalStateSnapshot().cursorStyle == .blinkBar)
        #expect(next.fallbackFonts.first?.fontName == saved.arabic)
        try performCommandNumber(0, in: window)
        #expect(pane.font.pointSize == 18)
        #expect(next.font.pointSize == 18)
        try performMenuItem("View", "Zoom Out")
        #expect(next.font.pointSize == 17)
        #expect(TerminalFonts.load(from: defaults).size == 18)
        #expect(pane.process.shellPid == pid)
        #expect(pane.process.running)
    }

    @Test func backgroundSettingsApplyAndRemoveBlur() async throws {
        let app = NSApplication.shared
        let menu = app.mainMenu
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.selectedTab?.split.window?.orderOut(nil)
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            defaults.removePersistentDomain(forName: suite)
            app.mainMenu = menu
        }
        let first = try #require(delegate.selectedTab?.focusedPane)
        let window = try #require(first.window)
        let content = try #require(window.contentView)
        func applyOpacity(_ value: String, blur: Bool) async throws {
            try performMenuItem("Harf", "Settings…")
            let root = try #require(window.attachedSheet?.contentView)
            try selectSettings("Appearance", in: root)
            let picker = try #require(descendants(of: root).compactMap { $0 as? NSPopUpButton }.first {
                $0.accessibilityLabel() == "Background opacity"
            })
            let toggle = try #require(buttons(in: root).first { $0.title == "Blur behind window" })
            picker.selectItem(withTitle: value)
            #expect(picker.sendAction(picker.action, to: picker.target))
            #expect(toggle.isEnabled == (value != "100%"))
            if toggle.isEnabled { toggle.state = blur ? .on : .off }
            let apply = try #require(buttons(in: root).first { $0.title == "Apply" })
            apply.performClick(nil)
            try await waitUntil { window.attachedSheet == nil }
        }
        #expect(window.isOpaque)
        try await applyOpacity("75%", blur: true)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        #expect(window.isOpaque == reduced)
        #expect(window.alphaValue == 1)
        #expect(content.subviews.compactMap { $0 as? NSVisualEffectView }.count == (reduced ? 0 : 1))
        #expect(TerminalPreferences.load(from: defaults).opacity == 75)
        delegate.addTab(nil)
        let second = try #require(delegate.selectedTab?.focusedPane)
        for pane in [first, second] {
            #expect(pane.backgroundOpacity == (reduced ? 1 : 0.75))
            #expect(pane.nativeForegroundColor.alphaComponent == 1)
        }
        try await applyOpacity("75%", blur: false)
        #expect(!content.subviews.contains { $0 is NSVisualEffectView })
        try await applyOpacity("100%", blur: false)
        #expect(window.isOpaque)
        #expect(first.backgroundOpacity == 1 && second.backgroundOpacity == 1)
    }

    @Test func colorEditorAppliesToOpenAndNewTabsAndPersists() async throws {
        let suite = "com.siliconile.harf.tests.colors.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(TerminalColorSettings.load(from: defaults).choice == .apprentice)
        TerminalPreferences(opacity: 75).save(to: defaults)

        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let delegate = HarfAppDelegate(environment: [
            "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "ZDOTDIR": "/var/empty"
        ], defaults: defaults)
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
        TerminalPreferences(opacity: 75).save(to: defaults)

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
            #expect(pane.backgroundOpacity == (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.75))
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

    private func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }
}
