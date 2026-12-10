import AppKit
import os

/// PTY output arrives off the main actor. Only the first batch in a period of
/// inactivity can schedule the UI update, even if both panes are producing output.
final class TabActivity: Sendable {
    private struct State: Sendable {
        var generation = 0
        var armed = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func setHidden(_ hidden: Bool) {
        state.withLock {
            $0.generation += 1
            $0.armed = hidden
        }
    }

    func recordOutput() -> Int? {
        state.withLock {
            guard $0.armed else { return nil }
            $0.armed = false
            return $0.generation
        }
    }

    func isCurrent(_ generation: Int) -> Bool {
        state.withLock { $0.generation == generation }
    }
}

@MainActor
final class TerminalTab {
    let number: Int
    let split = HarfSplitView()
    let activity = TabActivity()
    private(set) var panes: [HarfTerminalView] = []
    weak var lastFocusedPane: HarfTerminalView?
    var hasUnreadOutput = false
    var customTitle: String?
    var sessionTitle: String?
    var fullTitle: String { customTitle ?? sessionTitle ?? "Terminal \(number)" }
    var title: String { customTitle ?? sessionTitle.map { TerminalSessionTitle.display($0) } ?? "Terminal \(number)" }
    private var frames: [ObjectIdentifier: HarfPaneFrame] = [:]

    init(number: Int) {
        self.number = number
        split.dividerStyle = .thin
        split.autoresizingMask = [.width, .height]
    }

    var focusedPane: HarfTerminalView? {
        if let responder = split.window?.firstResponder as? NSView,
           let pane = panes.first(where: { responder === $0 || responder.isDescendant(of: $0) }) {
            return pane
        }
        return lastFocusedPane ?? panes.first
    }

    func append(_ pane: HarfTerminalView) -> HarfPaneFrame {
        panes.append(pane)
        let frame = HarfPaneFrame(terminal: pane)
        frames[ObjectIdentifier(pane)] = frame
        split.addArrangedSubview(frame)
        updatePaneHeaders()
        arrange(sideBySide: split.isVertical)
        return frame
    }

    func arrange(sideBySide: Bool) {
        split.isVertical = sideBySide
        split.adjustSubviews()
        if panes.count == 2 {
            let length = sideBySide ? split.bounds.width : split.bounds.height
            if length > split.dividerThickness {
                split.setPosition((length - split.dividerThickness) / 2, ofDividerAt: 0)
            }
        }
        split.layoutSubtreeIfNeeded()
    }

    func updatePaneHeaders() {
        let active = lastFocusedPane ?? panes.first
        for (index, pane) in panes.enumerated() {
            frames[ObjectIdentifier(pane)]?.update(number: index + 1, split: panes.count > 1, active: pane === active)
        }
    }

    func remove(_ pane: HarfTerminalView) {
        pane.closeSession()
        panes.removeAll { $0 === pane }
        if let frame = frames.removeValue(forKey: ObjectIdentifier(pane)) {
            split.removeArrangedSubview(frame)
            frame.removeFromSuperview()
        }
        if lastFocusedPane === pane { lastFocusedPane = panes.first }
        updatePaneHeaders()
        split.adjustSubviews()
        split.layoutSubtreeIfNeeded()
    }

    func close() {
        activity.setHidden(false)
        for pane in panes { remove(pane) }
        split.removeFromSuperview()
    }
}
