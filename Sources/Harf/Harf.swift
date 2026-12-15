import AppKit
import SwiftTerm

@main
@MainActor
struct Harf {
    static func main() {
        let app = NSApplication.shared
        let delegate = HarfAppDelegate(configurationURL: HarfConfiguration.location())
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
func makeTerminal(frame: NSRect, scheme: TerminalColorScheme = .apprentice,
                  fonts: TerminalFonts = TerminalFonts(), preferences: TerminalPreferences = .init(), configuration: HarfConfiguration = .init()) -> HarfTerminalView {
    let options = TerminalOptions(cursorStyle: preferences.cursor, scrollback: preferences.scrollback,
                                  initialBidiState: configuration.direction, maximumOscBytes: 8 * 1024 * 1024)
    let view = HarfTerminalView(
        frame: frame,
        font: fonts.font,
        options: options
    )
    if !configuration.bidi { view.bidiHostPolicy = .legacyLeftToRight }
    fonts.apply(to: view)
    scheme.apply(to: view)
    view.findBarProvider = { HarfFindBar() }
    view.suspendsRenderingWhenNotVisible = true
    view.autoresizingMask = [.width, .height]
    return view
}

func shellEnvironment(from inherited: [String: String]) -> [String] {
    var environment = inherited
    environment["TERM"] = "xterm-256color"
    environment["COLORTERM"] = "truecolor"
    if environment["LANG"]?.isEmpty != false {
        environment["LANG"] = "en_US.UTF-8"
    }
    return environment.map { "\($0.key)=\($0.value)" }
}
