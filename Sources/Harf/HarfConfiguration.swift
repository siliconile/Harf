import AppKit
import SwiftTerm
import TOMLDecoder

struct HarfConfiguration: Equatable {
    struct Problem: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func location(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let directory: URL
        if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            directory = URL(fileURLWithPath: xdg, isDirectory: true)
        } else {
            directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        }
        return directory.appendingPathComponent("harf/harf.toml")
    }

    static let template = """
    # Harf reloads on save by default. Toggle Harf > Live Config Reload.
    # Uncomment only the settings you want this file to control.
    # Remove a key to restore its value from Settings on the next reload.

    [font]
    # family = "Menlo"
    # arabic_family = "Geeza Pro"
    # size = 15
    # line_height = 1.2

    [window]
    # opacity = 0.95
    # blur = true
    # padding = 12

    [terminal]
    # scrollback = 10_000
    # cursor = "steadyBlock"
    # renderer = "auto"

    [arabic]
    # bidi = true
    # direction = "auto" # Initial direction for new panes: auto, ltr or rtl

    """

    static func createIfMissing(at url: URL) throws {
        let files = FileManager.default
        guard !files.fileExists(atPath: url.path) else { return }
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(template.utf8).write(to: url, options: .withoutOverwriting)
    }

    @MainActor static func read(at url: URL) throws -> Self {
        try parse(readText(at: url))
    }

    static func readText(at url: URL) throws -> String {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return "" }
            throw Problem(String(cString: strerror(errno)))
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw Problem("Expected a regular configuration file.")
        }
        let limit = 64 * 1024
        guard info.st_size <= limit else { throw Problem("Configuration exceeds 64 KiB.") }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Problem("Configuration exceeds 64 KiB.") }
        guard let text = String(data: data, encoding: .utf8) else { throw Problem("Expected UTF-8 text.") }
        return text
    }

    private(set) var keys = Set<String>()
    private var font = TerminalFonts()
    private var terminal = TerminalPreferences()
    private(set) var padding: CGFloat = 0
    private(set) var bidi = true
    private(set) var direction = BidiPresentationState.default

    // Use the same field mask in both directions. Saving unlocked controls
    // must preserve the GUI values currently hidden by the file.
    func fonts(over base: TerminalFonts, restoring saved: TerminalFonts? = nil) -> TerminalFonts {
        var result = base
        let source = saved ?? font
        if keys.contains("font.family") { result.primary = source.primary }
        if keys.contains("font.arabic_family") { result.arabic = source.arabic }
        if keys.contains("font.size") { result.size = source.size }
        if keys.contains("font.line_height") { result.height = source.height }
        return result
    }

    func preferences(over base: TerminalPreferences, restoring saved: TerminalPreferences? = nil) -> TerminalPreferences {
        var result = base
        let source = saved ?? terminal
        if keys.contains("terminal.cursor") { result.cursor = source.cursor }
        if keys.contains("terminal.scrollback") { result.scrollback = source.scrollback }
        if keys.contains("terminal.renderer") { result.metal = source.metal }
        if keys.contains("window.opacity") { result.opacity = source.opacity }
        if keys.contains("window.blur") { result.blur = source.blur }
        return result
    }

    @MainActor static func parse(_ text: String) throws -> Self {
        let root = try TOMLTable(source: text)
        var config = Self()
        for section in root.keys {
            guard ["font", "window", "terminal", "arabic"].contains(section) else {
                throw Problem("Unknown section [\(section)].")
            }
            let table = try root.table(forKey: section)
            for key in table.keys {
                let path = section + "." + key
                func invalid(_ expected: String) -> Problem { Problem("\(path) expects \(expected).") }
                func percent(_ values: [Int]) throws -> Int {
                    let number: Double
                    if let integer = try? table.integer(forKey: key) { number = Double(integer) }
                    else { number = try table.float(forKey: key) }
                    guard let match = values.first(where: { Double($0) / 100 == number }) else {
                        throw invalid(values.map { String(Double($0) / 100) }.joined(separator: ", "))
                    }
                    return match
                }
                switch path {
                case "font.family", "font.arabic_family":
                    let name = try table.string(forKey: key)
                    guard let face = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: 14),
                          face.familyName?.caseInsensitiveCompare(name) == .orderedSame else {
                        throw invalid("an installed font family (\(name) was not found)")
                    }
                    if key == "family" {
                        guard face.isFixedPitch else { throw invalid("a monospaced font") }
                        config.font.primary = face.fontName
                    } else {
                        guard TerminalFonts.supportsArabic(face) else { throw invalid("a font with Arabic glyphs") }
                        config.font.arabic = face.fontName
                    }
                case "font.size":
                    let size = Int(try table.integer(forKey: key))
                    guard TerminalFonts.sizes.contains(size) else { throw invalid("8–36") }
                    config.font.size = size
                case "font.line_height": config.font.height = try percent(TerminalFonts.heights)
                case "window.opacity": config.terminal.opacity = try percent(TerminalPreferences.opacities)
                case "window.blur": config.terminal.blur = try table.bool(forKey: key)
                case "window.padding":
                    let value = try table.integer(forKey: key)
                    guard (0...48).contains(value) else { throw invalid("0–48 points") }
                    config.padding = CGFloat(value)
                case "terminal.scrollback":
                    let value = Int(try table.integer(forKey: key))
                    guard TerminalPreferences.limits.contains(value) else { throw invalid("one of \(TerminalPreferences.limits)") }
                    config.terminal.scrollback = value
                case "terminal.cursor":
                    guard let cursor = CursorStyle(tagName: try table.string(forKey: key)) else {
                        throw invalid(CursorStyle.allCases.map(\.tagName).joined(separator: ", "))
                    }
                    config.terminal.cursor = cursor
                case "terminal.renderer":
                    switch try table.string(forKey: key) {
                    case "auto", "core_graphics": config.terminal.metal = false
                    case "metal": config.terminal.metal = true
                    default: throw invalid("auto, core_graphics or metal")
                    }
                case "arabic.bidi": config.bidi = try table.bool(forKey: key)
                case "arabic.direction":
                    switch try table.string(forKey: key) {
                    case "auto": break
                    case "ltr": config.direction.autodetectDirection = false
                    case "rtl":
                        config.direction.autodetectDirection = false
                        config.direction.fallbackDirection = .rightToLeft
                    default: throw invalid("auto, ltr or rtl")
                    }
                case "arabic.shaping":
                    guard try table.bool(forKey: key) else {
                        throw Problem("SwiftTerm does not support disabling Arabic shaping independently.")
                    }
                default: throw Problem("Unknown setting \(path).")
                }
                config.keys.insert(path)
            }
        }
        return config
    }
}
