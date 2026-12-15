import AppKit
import os

/// PTY output arrives off the main actor. Only the first batch in a period of
/// inactivity can schedule the UI update, even if multiple panes are producing output.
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
    static let maximumPanes = 3

    let number: Int
    let view = NSView()
    let split = HarfSplitView()
    let activity = TabActivity()
    private(set) var panes: [HarfTerminalView] = []
    weak var lastFocusedPane: HarfTerminalView?
    var hasUnreadOutput = false
    var customTitle: String?
    var pendingSession: WorkspaceSession.Tab?
    var sessionTitle: String?
    var fullTitle: String { customTitle ?? sessionTitle ?? "Terminal \(number)" }
    var title: String { customTitle ?? sessionTitle.map { TerminalSessionTitle.display($0) } ?? "Terminal \(number)" }
    private struct Zoom {
        let frame: HarfPaneFrame
        let parent: HarfSplitView
        let placeholder: NSView
        let originalMask: NSView.AutoresizingMask
        let translatesMask: Bool
    }

    private var zoom: Zoom?
    var isZoomed: Bool { zoom != nil }
    private var frames: [ObjectIdentifier: HarfPaneFrame] = [:]

    init(number: Int) {
        self.number = number
        split.dividerStyle = .thin
        split.autoresizingMask = [.width, .height]
        view.autoresizingMask = [.width, .height]
        view.addSubview(split)
    }

    func frame(for pane: HarfTerminalView) -> HarfPaneFrame? {
        frames[ObjectIdentifier(pane)]
    }

    func zoomPane(_ pane: HarfTerminalView) {
        guard panes.count > 1, zoom == nil, let frame = frames[ObjectIdentifier(pane)],
              let parent = frame.superview as? HarfSplitView else { return }
        let placeholder = NSView(frame: frame.frame)
        zoom = Zoom(frame: frame, parent: parent, placeholder: placeholder, originalMask: frame.autoresizingMask,
                    translatesMask: frame.translatesAutoresizingMaskIntoConstraints)
        replace(frame, with: placeholder, in: parent)
        split.isHidden = true
        frame.translatesAutoresizingMaskIntoConstraints = true
        frame.frame = view.bounds
        frame.autoresizingMask = [.width, .height]
        view.addSubview(frame)
        view.layoutSubtreeIfNeeded()
    }

    func restoreZoom() {
        guard let zoom else { return }
        self.zoom = nil
        zoom.frame.removeFromSuperview()
        zoom.frame.translatesAutoresizingMaskIntoConstraints = zoom.translatesMask
        zoom.frame.autoresizingMask = zoom.originalMask
        replace(zoom.placeholder, with: zoom.frame, in: zoom.parent)
        split.isHidden = false
        view.layoutSubtreeIfNeeded()
    }

    private func replace(_ old: NSView, with new: NSView, in parent: HarfSplitView) {
        let siblings = parent.arrangedSubviews
        guard let index = siblings.firstIndex(of: old) else { return }
        let layout = siblings.map(\.frame)
        parent.detach(old)
        new.frame = layout[index]
        parent.insertArrangedSubview(new, at: index)
        for (view, frame) in zip(parent.arrangedSubviews, layout) { view.frame = frame }
    }

    var focusedPane: HarfTerminalView? {
        if let responder = split.window?.firstResponder as? NSView,
           let pane = panes.first(where: { responder === $0 || responder.isDescendant(of: $0) }) {
            return pane
        }
        return lastFocusedPane ?? panes.first
    }

    func append(_ pane: HarfTerminalView, after source: HarfTerminalView?, sideBySide: Bool) -> HarfPaneFrame {
        let frame = HarfPaneFrame(terminal: pane)
        let sourceFrame = source.flatMap { frames[ObjectIdentifier($0)] }
        if let sourceFrame, let parent = sourceFrame.superview as? HarfSplitView,
           let index = parent.arrangedSubviews.firstIndex(of: sourceFrame) {
            if parent.arrangedSubviews.count == 1 {
                parent.isVertical = sideBySide
                parent.addArrangedSubview(frame)
                parent.balance()
            } else {
                let branch = HarfSplitView(frame: sourceFrame.frame)
                branch.dividerStyle = .thin
                branch.isVertical = sideBySide
                parent.detach(sourceFrame)
                parent.insertArrangedSubview(branch, at: index)
                branch.addArrangedSubview(sourceFrame)
                branch.addArrangedSubview(frame)
                parent.adjustSubviews()
                branch.balance()
            }
        } else {
            split.addArrangedSubview(frame)
            split.adjustSubviews()
        }
        panes.append(pane)
        frames[ObjectIdentifier(pane)] = frame
        updatePaneHeaders()
        split.layoutSubtreeIfNeeded()
        return frame
    }

    func updatePaneHeaders() {
        let active = lastFocusedPane ?? panes.first
        for (index, pane) in panes.enumerated() {
            frames[ObjectIdentifier(pane)]?.update(number: index + 1, split: panes.count > 1, active: pane === active)
        }
    }

    func remove(_ pane: HarfTerminalView) {
        restoreZoom()
        pane.closeSession()
        panes.removeAll { $0 === pane }
        if let frame = frames.removeValue(forKey: ObjectIdentifier(pane)),
           let parent = frame.superview as? HarfSplitView {
            parent.detach(frame)
            if parent !== split, let survivor = parent.arrangedSubviews.first,
               let index = split.arrangedSubviews.firstIndex(of: parent) {
                survivor.frame = parent.frame
                parent.detach(survivor)
                split.detach(parent)
                split.insertArrangedSubview(survivor, at: index)
            } else if let branch = split.arrangedSubviews.first as? HarfSplitView,
                      split.arrangedSubviews.count == 1 {
                split.isVertical = branch.isVertical
                let children = branch.arrangedSubviews
                split.detach(branch)
                for child in children {
                    branch.detach(child)
                    split.addArrangedSubview(child)
                }
                split.balance()
            }
        }
        if lastFocusedPane === pane { lastFocusedPane = panes.first }
        updatePaneHeaders()
        split.adjustSubviews()
        split.layoutSubtreeIfNeeded()
    }

    func close() {
        activity.setHidden(false)
        for pane in panes { remove(pane) }
        view.removeFromSuperview()
    }
}

extension TerminalTab {
    func snapshot() -> WorkspaceSession.Tab {
        if var saved = pendingSession {
            saved.title = customTitle
            return saved
        }
        let focused = focusedPane.flatMap { panes.firstIndex(of: $0) } ?? 0
        let directories = panes.map { pane in
            (pane.process.running ? TerminalSessionTitle.workingDirectory(shellPID: pane.process.shellPid) : nil)
                ?? FileManager.default.homeDirectoryForCurrentUser.path
        }
        var children = split.arrangedSubviews
        let branchIndex = children.firstIndex { $0 is HarfSplitView }
        let branch = branchIndex.flatMap { children[$0] as? HarfSplitView }
        if let branch, let branchIndex, branch.arrangedSubviews.count == 2 {
            children[branchIndex] = branch.arrangedSubviews[0]
            children.append(branch.arrangedSubviews[1])
        }
        let order = children.compactMap { child -> Int? in
            let frame = child === zoom?.placeholder ? zoom?.frame : child as? HarfPaneFrame
            return panes.firstIndex { $0 === frame?.terminal }
        }
        return .init(title: customTitle, directories: directories, focused: focused, zoomed: isZoomed,
                     root: panes.count > 1 ? .init(split) : nil, branch: branch.map(WorkspaceSession.Divider.init),
                     branchIndex: branchIndex, order: order)
    }

    func restoreLayout(_ saved: WorkspaceSession.Tab) {
        let createdPanes = panes
        for (index, original) in saved.order.enumerated() { panes[original] = createdPanes[index] }
        saved.root?.apply(to: split)
        if let index = saved.branchIndex, let branch = split.arrangedSubviews[index] as? HarfSplitView {
            saved.branch?.apply(to: branch)
        }
        lastFocusedPane = panes[saved.focused]
        updatePaneHeaders()
        if saved.zoomed { zoomPane(panes[saved.focused]) }
        view.layoutSubtreeIfNeeded()
    }
}
