import AppKit
import SwiftTerm

struct TerminalFonts: Codable, Equatable {
    static let key = "terminalFonts.v1"
    static let sizes = 8...36
    static let heights = [100, 110, 120, 130, 140, 150]
    var primary: String?
    var arabic: String?
    var size = 14
    var height = 100

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              sizes.contains(value.size), heights.contains(value.height) else { return Self() }
        return value
    }

    @MainActor static func supportsArabic(_ face: NSFont) -> Bool {
        let sample = Array("العربية".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: sample.count)
        return CTFontGetGlyphsForCharacters(face, sample, &glyphs, sample.count)
    }

    @MainActor var font: NSFont {
        if let primary, let face = NSFont(name: primary, size: CGFloat(size)), face.isFixedPitch { return face }
        return .monospacedSystemFont(ofSize: CGFloat(size), weight: .regular)
    }

    @MainActor func apply(to view: TerminalView) {
        let face = font
        if view.font != face { view.font = face }
        let fallback = arabic.flatMap { NSFont(name: $0, size: CGFloat(size)) }
        if view.fallbackFonts.first?.fontName != fallback?.fontName {
            view.fallbackFonts = fallback.map { [$0] } ?? []
        }
        let spacing = CGFloat(height) / 100
        if view.lineSpacing != spacing { view.lineSpacing = spacing }
    }
}
