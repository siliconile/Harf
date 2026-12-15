import AppKit
import Carbon.HIToolbox

enum QuickShortcut: String, CaseIterable {
    case space, enter, backtick, off

    static let key = "quickTerminal.hotKey"

    static func load(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .space
    }

    var label: String {
        switch self {
        case .space: "⌃⌥Space"
        case .enter: "⌃⌥Return"
        case .backtick: "⌃⌥`"
        case .off: "Off"
        }
    }

    var code: Int? {
        switch self {
        case .space: kVK_Space
        case .enter: kVK_Return
        case .backtick: kVK_ANSI_Grave
        case .off: nil
        }
    }
}

@MainActor
final class QuickHotKey {
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private(set) var active = QuickShortcut.off

    func register(_ shortcut: QuickShortcut) -> Bool {
        guard shortcut != active else { return true }
        guard let code = shortcut.code else { stop(); return true }
        let target = GetApplicationEventTarget()
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(target, { _, event, _ in
                var id = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                                        nil, &id) == noErr, id.signature == 0x48617266, id.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                MainActor.assumeIsolated {
                    (NSApp.delegate as? HarfAppDelegate)?.toggleQuickTerminal()
                }
                return noErr
            }, 1, &spec, nil, &handler)
            guard status == noErr else { return false }
        }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x48617266, id: 1) // Harf
        guard RegisterEventHotKey(UInt32(code), UInt32(controlKey | optionKey), id, target, 0, &next) == noErr else {
            if registration == nil { stop() }
            return false
        }
        if let registration { UnregisterEventHotKey(registration) }
        registration = next
        active = shortcut
        return true
    }

    func stop() {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
        active = .off
    }
}

enum QuickTerminal {
    static func frame(in visible: NSRect) -> NSRect {
        let height = min(visible.height, max(280, (visible.height * 0.45).rounded()))
        return NSRect(x: visible.minX, y: visible.maxY - height, width: visible.width, height: height)
    }

    @MainActor static func position(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        window.setFrame(frame(in: screen.visibleFrame), display: true)
    }
}
