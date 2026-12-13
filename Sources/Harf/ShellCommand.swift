import Foundation
import os
import SwiftTerm

enum ShellCommand: Equatable, Sendable {
    case unavailable
    case ready
    case running(ContinuousClock.Instant)
    case finished(code: UInt8?, duration: Duration)

    var atPrompt: Bool {
        switch self {
        case .ready, .finished: true
        default: false
        }
    }

    var summary: String? {
        switch self {
        case .unavailable, .ready: return nil
        case .running: return "Running"
        case let .finished(code, duration):
            let status = code.map { $0 == 0 ? "✓" : "Exit \($0)" } ?? "Finished"
            let elapsed = duration < .milliseconds(1) ? "<1ms" : duration.formatted(
                .units(allowed: [.hours, .minutes, .seconds, .milliseconds], width: .narrow, maximumUnitCount: 2)
            )
            return status + " · " + elapsed
        }
    }

    // OSC payloads are untrusted. Never use reports to authorize actions.
    @discardableResult
    mutating func receive(_ bytes: [UInt8], now: ContinuousClock.Instant) -> Bool {
        guard let action = bytes.first, bytes.count == 1 || bytes[1] == 59 else { return false }
        switch action {
        case 65: // A: primary prompt. Ignore continuation and right-hand prompts.
            guard bytes.count <= 512 else { return false }
            let fields = bytes.split(separator: 59)
            guard !fields.contains(where: { $0.starts(with: "k=".utf8) && !$0.elementsEqual("k=i".utf8) }) else { return false }
            if !atPrompt { self = .ready }
        case 67: // C: command output begins, possibly with fish metadata.
            if case .running = self { return false }
            self = .running(now)
        case 68: // D: completion, optionally followed by an exit status.
            guard case let .running(start) = self else { return false }
            let field = bytes.dropFirst(2).prefix(4).prefix(while: { $0 != 59 })
            let code = field.count <= 3 && field.allSatisfy { (48...57).contains($0) }
                ? UInt8(String(decoding: field, as: UTF8.self)) : nil
            self = .finished(code: code, duration: start.duration(to: now))
        default: return false
        }
        return true
    }
}

struct CommandRecord: Equatable, Sendable {
    let text: String
    let result: ShellCommand

    static func decode(_ payload: [UInt8]) -> String? {
        let prefix = "C;cmdline_url=".utf8
        guard payload.count <= 6200, payload.starts(with: prefix),
              let encoded = String(bytes: payload.dropFirst(prefix.count).prefix(while: { $0 != 59 }), encoding: .utf8),
              let text = encoded.removingPercentEncoding, text.utf8.count <= 2048,
              text.first?.isWhitespace == false,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        return text
    }
}

// SwiftTerm delivers OSC events in order on a serial queue. Timestamp them there
// and allow at most one pending main-thread refresh per pane.
final class ShellCommandMonitor: Sendable {
    enum MarkEvent: Sendable {
        case prompt(Int?)
        case completion(UInt8?)
    }

    private struct State: Sendable {
        var command = ShellCommand.unavailable
        var marks: [MarkEvent] = []
        var historyEnabled = true
        var currentLine: String?
        var history: [CommandRecord] = []
        var pending = false
        var longCompletion: ShellCommand?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var history: [CommandRecord] { state.withLock { $0.history.reversed() } }

    func clearHistory(enabled: Bool = true) {
        state.withLock {
            $0.historyEnabled = enabled
            $0.history.removeAll()
            $0.currentLine = nil
        }
    }

    func record(_ event: TerminalOscEvent, now: ContinuousClock.Instant = .now) -> Bool {
        return state.withLock {
            guard $0.command.receive(event.payload, now: now) else { return false }
            if $0.historyEnabled {
                if event.payload.first == 67 {
                    $0.currentLine = CommandRecord.decode(event.payload)
                } else {
                    if event.payload.first == 68, let text = $0.currentLine {
                        if $0.history.count == 200 { $0.history.removeFirst() }
                        $0.history.append(CommandRecord(text: text, result: $0.command))
                    }
                    $0.currentLine = nil
                }
            }
            // Prompt redraws can move the anchor even without a status change.
            if $0.marks.count >= 256 { $0.marks = [.prompt(nil)] }
            if event.payload.first == 65 {
                $0.marks.append(.prompt(event.cursor.row))
            } else if case .finished(let code, _) = $0.command {
                $0.marks.append(.completion(code))
            }
            // A subsequent prompt or pasted command may arrive before the UI drains this batch.
            if event.payload.first == 68, case .finished(_, let duration) = $0.command, duration >= .seconds(10) {
                $0.longCompletion = $0.command
            }
            guard !$0.pending else { return false }
            $0.pending = true
            return true
        }
    }

    func take() -> (command: ShellCommand, longCompletion: ShellCommand?, marks: [MarkEvent]) {
        state.withLock {
            $0.pending = false
            let completion = $0.longCompletion
            $0.longCompletion = nil
            defer { $0.marks = [] }
            return ($0.command, completion, $0.marks)
        }
    }
}
