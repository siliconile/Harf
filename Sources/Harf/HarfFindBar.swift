import AppKit
import SwiftTerm

@MainActor
final class HarfFindBar: NSView, TerminalFindBar, NSSearchFieldDelegate {
    weak var findBarDelegate: TerminalFindBarDelegate?
    private var statusHeight: NSLayoutConstraint!
    private let field = NSSearchField()
    private let statusLabel = NSTextField(labelWithString: "No matches")
    private var pendingSearch: DispatchWorkItem?
    var options: SearchOptions { SearchOptions() }

    var searchText: String {
        get { field.stringValue }
        set {
            pendingSearch?.cancel()
            pendingSearch = nil
            field.stringValue = newValue
        }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 264, height: 38))
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 8

        field.placeholderString = "Find in terminal"
        field.setAccessibilityLabel("Find in terminal")
        field.delegate = self
        field.font = .systemFont(ofSize: 12)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let previous = chromeButton("chevron.up", label: "Previous Match", target: self, action: #selector(previousMatch))
        let next = chromeButton("chevron.down", label: "Next Match", target: self, action: #selector(nextMatch))
        let close = chromeButton("xmark", label: "Close Find", target: self, action: #selector(closeFind))
        let row = NSStackView(views: [field, previous, next, close])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 2
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.isHidden = true
        addSubview(statusLabel)
        statusHeight = statusLabel.heightAnchor.constraint(equalToConstant: 0)
        statusHeight.isActive = true
        refreshColors()
        let preferredWidth = field.widthAnchor.constraint(greaterThanOrEqualToConstant: 120)
        preferredWidth.priority = .defaultHigh
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            statusLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 4),
            statusLabel.topAnchor.constraint(equalTo: row.bottomAnchor),
            statusLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            preferredWidth
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func refreshColors() {
        layer?.backgroundColor = HarfPalette.chrome.cgColor
        layer?.borderColor = HarfPalette.stroke.cgColor
        statusLabel.textColor = HarfPalette.text
        for case let row as NSStackView in subviews {
            for case let button as NSButton in row.arrangedSubviews { button.contentTintColor = HarfPalette.text }
        }
    }

    func focusSearchField() {
        window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    override func viewDidHide() {
        super.viewDidHide()
        pendingSearch?.cancel()
        pendingSearch = nil
    }

    func setFindStatus(_ status: TerminalFindStatus) {
        statusLabel.isHidden = status != .notFound
        statusHeight.constant = status == .notFound ? 16 : 0
        field.toolTip = status == .notFound ? "No matches" : nil
        field.setAccessibilityHelp(field.toolTip)
    }

    func controlTextDidChange(_ notification: Notification) {
        pendingSearch?.cancel()
        let task = DispatchWorkItem { [weak self] in
            self?.flushSearch()
        }
        pendingSearch = task
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: task)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            moveMatch(forward: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            closeFind()
            return true
        default:
            return false
        }
    }

    private func flushSearch() {
        pendingSearch?.cancel()
        pendingSearch = nil
        findBarDelegate?.findBarSearchTextChanged(self)
    }

    private func moveMatch(forward: Bool) {
        if pendingSearch != nil {
            flushSearch()
            if forward { return }
        }
        findBarDelegate?.findBar(self, findNext: forward)
    }

    @objc private func previousMatch() { moveMatch(forward: false) }
    @objc private func nextMatch() { moveMatch(forward: true) }
    @objc private func closeFind() { findBarDelegate?.findBarClose(self) }
}
