import AppKit
import SwiftTerm

struct TerminalRGB: Codable, Equatable {
    let value: UInt32

    var isValid: Bool { value <= 0xFFFFFF }

    private var components: (red: UInt8, green: UInt8, blue: UInt8) {
        (UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8),
         UInt8(truncatingIfNeeded: value))
    }

    var hex: String { String(format: "#%06X", value) }

    var nativeColor: NSColor {
        let rgb = components
        return NSColor(srgbRed: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255,
                       blue: CGFloat(rgb.blue) / 255, alpha: 1)
    }

    var terminalColor: SwiftTerm.Color {
        let rgb = components
        return SwiftTerm.Color(red8: UInt16(rgb.red), green8: UInt16(rgb.green), blue8: UInt16(rgb.blue))
    }

    init(_ value: UInt32) { self.value = value }

    init?(nativeColor: NSColor) {
        guard let color = nativeColor.usingColorSpace(.sRGB) else { return nil }
        func byte(_ component: CGFloat) -> UInt32 {
            UInt32((min(1, max(0, component)) * 255).rounded())
        }
        value = (byte(color.redComponent) << 16) | (byte(color.greenComponent) << 8) | byte(color.blueComponent)
    }
}

struct TerminalColorScheme: Codable, Equatable {
    var foreground: TerminalRGB
    var background: TerminalRGB
    var cursor: TerminalRGB
    var cursorText: TerminalRGB
    var selection: TerminalRGB
    var selectionText: TerminalRGB
    var ansi: [TerminalRGB]

    var isValid: Bool {
        ansi.count == 16 &&
        ([foreground, background, cursor, cursorText, selection, selectionText] + ansi).allSatisfy(\.isValid)
    }

    /// Apprentice Default, taken from the TerminalColors Ghostty export.
    static let apprentice = TerminalColorScheme(
        foreground: TerminalRGB(0xBCBCBC), background: TerminalRGB(0x262626),
        cursor: TerminalRGB(0xBCBCBC), cursorText: TerminalRGB(0x262626),
        selection: TerminalRGB(0x87AFD7), selectionText: TerminalRGB(0x262626),
        ansi: [
            0x1C1C1C, 0xAF5F5F, 0x5F875F, 0x87875F, 0x5F87AF, 0x5F5F87, 0x5F8787, 0x6C6C6C,
            0x444444, 0xFF8700, 0x87AF87, 0xFFFFAF, 0x87AFD7, 0x8787AF, 0x5FAFAF, 0xFFFFFF
        ].map(TerminalRGB.init)
    )

    static let deus = preset(
        background: 0x2C323B, foreground: 0xEAEAEA, selection: 0xEAEAEA,
        selectionText: 0x2C323B, cursor: 0xEAEAEA, cursorText: 0x2C323B,
        ansi: [0x242A32, 0xD54E53, 0x98C379, 0xE5C07B, 0x83A598, 0xC678DD, 0x70C0BA, 0xEAEAEA,
               0x666666, 0xEC3E45, 0x90C966, 0xEDBF69, 0x73BA9F, 0xC858E9, 0x2BCEC2, 0xFFFFFF]
    )

    static let dracula = preset(
        background: 0x282A36, foreground: 0xF8F8F2, selection: 0x44475A,
        selectionText: 0xF8F8F2, cursor: 0xF8F8F2, cursorText: 0x282A36,
        ansi: [0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
               0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF]
    )

    static let everforestDark = preset(
        background: 0x2D353B, foreground: 0xD3C6AA, selection: 0x414B51,
        selectionText: 0xD3C6AA, cursor: 0xD3C6AA, cursorText: 0x2D353B,
        ansi: [0x343F44, 0xE67E80, 0xA7C080, 0xDBBC7F, 0x7FBBB3, 0xD699B6, 0x83C092, 0xD3C6AA,
               0x859289, 0xE67E80, 0xA7C080, 0xDBBC7F, 0x7FBBB3, 0xD699B6, 0x83C092, 0xD3C6AA]
    )

    static let icebergDark = preset(
        background: 0x161821, foreground: 0xC6C8D1, selection: 0x272C42,
        selectionText: 0xC6C8D1, cursor: 0xC6C8D1, cursorText: 0x161821,
        ansi: [0x1E2132, 0xE27878, 0xB4BE82, 0xE2A478, 0x84A0C6, 0xA093C7, 0x89B8C2, 0xC6C8D1,
               0x6B7089, 0xE98989, 0xC0CA8E, 0xE9B189, 0x91ACD1, 0xADA0D3, 0x95C4CE, 0xD2D4DE]
    )

    static let jellybeans = preset(
        background: 0x121212, foreground: 0xDEDEDE, selection: 0x474E91,
        selectionText: 0xF4F4F4, cursor: 0xFFA560, cursorText: 0xFFFFFF,
        ansi: [0x929292, 0xE27373, 0x94B979, 0xFFBA7B, 0x97BEDC, 0xE1C0FA, 0x00988E, 0xDEDEDE,
               0xBDBDBD, 0xFFA1A1, 0xBDDEAB, 0xFFDCA0, 0xB1D8F6, 0xFBDAFF, 0x1AB2A8, 0xFFFFFF]
    )

    private static func preset(background: UInt32, foreground: UInt32, selection: UInt32,
                                selectionText: UInt32, cursor: UInt32, cursorText: UInt32,
                                ansi: [UInt32]) -> TerminalColorScheme {
        TerminalColorScheme(
            foreground: TerminalRGB(foreground), background: TerminalRGB(background),
            cursor: TerminalRGB(cursor), cursorText: TerminalRGB(cursorText),
            selection: TerminalRGB(selection), selectionText: TerminalRGB(selectionText),
            ansi: ansi.map(TerminalRGB.init)
        )
    }

    static let classic = TerminalColorScheme(
        foreground: TerminalRGB(0xE8F0FA), background: TerminalRGB(0x0E1118),
        cursor: TerminalRGB(0x69C4FF), cursorText: TerminalRGB(0xE8F0FA),
        selection: TerminalRGB(0x00A6B2), selectionText: TerminalRGB(0x000000),
        ansi: SwiftTerm.Color.terminalAppColors.map {
            TerminalRGB((UInt32($0.red >> 8) << 16) | (UInt32($0.green >> 8) << 8) | UInt32($0.blue >> 8))
        }
    )

    @MainActor
    func apply(to view: TerminalView, opacity: CGFloat = 1) {
        view.nativeForegroundColor = foreground.nativeColor
        view.nativeBackgroundColor = background.nativeColor.withAlphaComponent(opacity)
        (view as? HarfTerminalView)?.marks.needsDisplay = true
        view.caretColor = cursor.nativeColor
        view.caretTextColor = cursorText.nativeColor
        view.selectedTextBackgroundColor = selection.nativeColor
        view.selectedTextForegroundColor = selectionText.nativeColor
        view.installColors(ansi.map(\.terminalColor))
    }
}

struct TerminalColorSettings: Codable, Equatable {
    enum Choice: String, Codable, CaseIterable {
        case apprentice
        case deus
        case dracula
        case everforestDark
        case icebergDark
        case jellybeans
        case classic
        case custom

        var title: String {
            switch self {
            case .apprentice: "Apprentice"
            case .deus: "Deus"
            case .dracula: "Dracula"
            case .everforestDark: "Everforest Dark"
            case .icebergDark: "Iceberg Dark"
            case .jellybeans: "Jellybeans"
            case .classic: "Harf Classic"
            case .custom: "Custom"
            }
        }
    }

    private static let key = "HarfTerminalColorSettings"

    var choice: Choice = .apprentice
    var custom: TerminalColorScheme?

    var scheme: TerminalColorScheme {
        switch choice {
        case .apprentice: .apprentice
        case .deus: .deus
        case .dracula: .dracula
        case .everforestDark: .everforestDark
        case .icebergDark: .icebergDark
        case .jellybeans: .jellybeans
        case .classic: .classic
        case .custom: custom ?? .apprentice
        }
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              var settings = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        if settings.custom?.isValid != true {
            settings.custom = nil
            if settings.choice == .custom { settings.choice = .apprentice }
        }
        return settings
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
