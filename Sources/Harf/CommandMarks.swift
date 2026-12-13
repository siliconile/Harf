import AppKit
import SwiftTerm

/// A single gutter per pane. Only store absolute prompt rows and exit codes.
final class CommandMarks: NSView {
    static let width: CGFloat = 12
    weak var terminal: HarfTerminalView?
    struct Mark: Equatable {
        let row: Int
        let code: UInt8?
    }
    private var history: [Mark] = []
    private var prompt: Int?
    private var columns: Int?
    private var firstRow = 0
    private var top = 0
    private(set) var visible: [Mark] = [] {
        didSet { if oldValue != visible { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    func reset() {
        prompt = nil
        history.removeAll()
        visible = []
        terminal?.notifyUpdateChanges = false
    }

    func receive(_ events: [ShellCommandMonitor.MarkEvent]) {
        guard !events.isEmpty else { return }
        guard let snapshot = geometry() else { prompt = nil; return }
        var capturedInBatch = false
        for event in events {
            switch event {
            case .prompt(let row):
                // OSC coordinates are screen-relative. The bottom row can be
                // reused by several prompts before the main queue drains.
                capturedInBatch = true
                prompt = row.map { snapshot.liveTopRow + $0 }
                if let prompt { history.removeAll { $0.row >= prompt } }
            case .completion(let code):
                defer { prompt = nil }
                guard let prompt, prompt >= firstRow, prompt < snapshot.cursorRow,
                      !capturedInBatch || snapshot.liveTopRow == 0 else { continue }
                history.append(Mark(row: prompt, code: code))
            }
        }
        if history.count > 128 { history.removeFirst(history.count - 128) }
        terminal?.notifyUpdateChanges = !history.isEmpty
        updateVisible(snapshot)
    }

    // An empty region gives us the retained origin and live grid without
    // copying any text. Width changes can reflow the entire history.
    private func geometry() -> TerminalContentSnapshot? {
        guard let snapshot = terminal?.terminalContentSnapshot(region: .rows(0..<0)),
              !snapshot.inputState.isAlternateBuffer else {
            visible = []
            return nil
        }
        let origin = snapshot.capturedRange.lowerBound
        if columns != snapshot.dimensions.cols || origin < firstRow { reset() }
        columns = snapshot.dimensions.cols
        firstRow = origin
        return snapshot
    }

    func refresh() {
        guard !history.isEmpty, let snapshot = geometry() else { return }
        updateVisible(snapshot)
    }

    private func updateVisible(_ snapshot: TerminalContentSnapshot) {
        guard let terminal else { return }
        if let oldest = history.first, oldest.row < firstRow {
            history.removeAll { $0.row < firstRow }
            if history.isEmpty { terminal.notifyUpdateChanges = false }
        }
        let offset = Double(snapshot.liveTopRow - firstRow) * terminal.scrollPosition
        top = firstRow + Int(offset.rounded())
        let range = top..<(top + snapshot.dimensions.rows)
        visible = history.compactMap { mark in
            guard range.contains(mark.row),
                  terminal.semanticCommandOutputRows(forPromptAt: mark.row - firstRow) != nil else { return nil }
            return Mark(row: mark.row - top, code: mark.code)
        }
    }

    private var lineHeight: CGFloat { terminal?.caretFrame.height ?? 0 }

    override func draw(_ dirtyRect: NSRect) {
        (terminal?.nativeBackgroundColor ?? HarfPalette.canvas).setFill()
        // AppKit can invalidate an area wider than this gutter.
        bounds.intersection(dirtyRect).fill()
        let height = lineHeight
        guard height > 0 else { return }
        for mark in visible {
            let y = (CGFloat(mark.row) + 0.5) * height
            let rect = NSRect(x: bounds.midX - 3, y: y - 3, width: 6, height: 6)
            switch mark.code {
            case 0:
                NSColor.systemGreen.setFill()
                NSBezierPath(ovalIn: rect).fill()
            case nil:
                HarfPalette.muted.setStroke()
                NSBezierPath(ovalIn: rect).stroke()
            default:
                NSColor.systemRed.setFill()
                rect.fill()
            }
        }
    }

    @discardableResult
    func activate(row: Int, copyTo board: NSPasteboard? = nil) -> Bool {
        let expected = top + row
        guard visible.contains(where: { $0.row == row }), let terminal else { return false }
        refresh()
        guard expected == top + row, visible.contains(where: { $0.row == row }) else { return false }
        let index = expected - firstRow
        if let board { return terminal.copyOutput(at: index, to: board) }
        return terminal.selectSemanticCommandOutput(forPromptAt: index)
    }

    override func mouseDown(with event: NSEvent) {
        terminal?.focusFromPointer()
        guard lineHeight > 0 else { return }
        let row = Int(convert(event.locationInWindow, from: nil).y / lineHeight)
        activate(row: row, copyTo: event.modifierFlags.contains(.command) ? .general : nil)
    }

    override func scrollWheel(with event: NSEvent) {
        terminal?.scrollWheel(with: event)
    }
}
