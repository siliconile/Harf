import SwiftTerm
import Foundation

struct TerminalPreferences: Equatable {
    static let limits = [0, 500, 1_000, 2_000, 5_000, 10_000, 20_000]
    var cursor: CursorStyle = .steadyBlock
    var scrollback = 2_000
    var metal = false
    static let opacities = Array(stride(from: 100, through: 50, by: -5))
    var opacity = 100
    var blur = false

    static func load(from defaults: UserDefaults) -> Self {
        let limit = defaults.object(forKey: "terminal.scrollback") as? Int
        let opacity = defaults.integer(forKey: "terminal.opacity")
        return Self(cursor: CursorStyle(tagName: defaults.string(forKey: "terminal.cursor") ?? "") ?? .steadyBlock,
                    scrollback: limit.flatMap { limits.contains($0) ? $0 : nil } ?? 2_000,
                    metal: defaults.bool(forKey: "terminal.metal"),
                    opacity: opacities.contains(opacity) ? opacity : 100,
                    blur: defaults.bool(forKey: "terminal.blur"))
    }

    func save(to defaults: UserDefaults) {
        defaults.set(cursor.tagName, forKey: "terminal.cursor")
        defaults.set(scrollback, forKey: "terminal.scrollback")
        defaults.set(opacity, forKey: "terminal.opacity")
        defaults.set(blur, forKey: "terminal.blur")
        defaults.set(metal, forKey: "terminal.metal")
    }
}
