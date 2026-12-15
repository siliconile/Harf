import AppKit

struct WorkspaceSession: Codable {
    static let preference = "restoreWorkspace"
    static let key = "workspace.v1"
    var selected: Int
    var tabs: [Tab]
    var windowFrame: NSRect?

    func restoredFrame(on screens: [NSRect], minimum: NSSize) -> NSRect? {
        guard let frame = windowFrame, !frame.isEmpty, !frame.isInfinite,
              [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy({ $0.isFinite }),
              var target = screens.first else { return nil }

        // The main display comes first and wins if the old display is gone.
        var bestArea: CGFloat = 0
        for screen in screens {
            let overlap = screen.intersection(frame)
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                target = screen
            }
        }
        let width = min(target.width, max(minimum.width, frame.width))
        let height = min(target.height, max(minimum.height, frame.height))
        let x = bestArea == 0 ? (target.midX - width / 2).rounded() : frame.minX
        let y = bestArea == 0 ? (target.midY - height / 2).rounded() : frame.minY
        return NSRect(x: min(max(x, target.minX), target.maxX - width),
                      y: min(max(y, target.minY), target.maxY - height),
                      width: width, height: height)
    }

    struct Divider: Codable {
        var vertical: Bool
        var fraction: CGFloat

        @MainActor init(_ split: HarfSplitView) {
            vertical = split.isVertical
            let first = split.arrangedSubviews.first?.frame ?? .zero
            let length = (vertical ? split.bounds.width : split.bounds.height) - split.dividerThickness
            fraction = length > 0 ? min(1, max(0, (vertical ? first.width : first.height) / length)) : 0.5
        }

        @MainActor func apply(to split: HarfSplitView) {
            split.adjustSubviews()
            let length = (vertical ? split.bounds.width : split.bounds.height) - split.dividerThickness
            if length > 0 {
                split.setPosition(length * fraction, ofDividerAt: 0)
            }
        }
    }

    struct Tab: Codable {
        var title: String?
        var directories: [String]
        var focused: Int
        var zoomed: Bool
        var root: Divider?
        var branch: Divider?
        var branchIndex: Int?
        // Pane indices in the order required to rebuild the split with append().
        var order: [Int]

        var valid: Bool {
            let count = directories.count
            return (1...3).contains(count) && directories.indices.contains(focused)
                && order.sorted() == Array(directories.indices)
                && directories.allSatisfy { $0.hasPrefix("/") && !$0.utf8.contains(0) }
                && (root != nil) == (count >= 2) && (branch != nil) == (count == 3)
                && (count == 3 ? [0, 1].contains(branchIndex ?? -1) : branchIndex == nil)
                && [root, branch].compactMap { $0 }.allSatisfy { (0...1).contains($0.fraction) }
        }

        func directory(at index: Int) -> String? {
            let path = directories[index]
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &folder),
                  folder.boolValue, FileManager.default.isExecutableFile(atPath: path) else { return nil }
            return path
        }
    }

    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: preference) as? Bool ?? true
    }

    var valid: Bool { tabs.indices.contains(selected) && tabs.allSatisfy(\.valid) }

    static func loadAll(from defaults: UserDefaults) -> [Self] {
        guard enabled(in: defaults), let data = defaults.data(forKey: key) else { return [] }
        let decoder = JSONDecoder()
        let sessions: [Self]
        if let legacy = try? decoder.decode(Self.self, from: data) {
            sessions = [legacy]
        } else {
            sessions = (try? decoder.decode([Self].self, from: data)) ?? []
        }
        return sessions.filter(\.valid)
    }

    static func load(from defaults: UserDefaults) -> Self? {
        loadAll(from: defaults).last
    }
}
