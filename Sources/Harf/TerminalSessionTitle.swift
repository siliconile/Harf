import Darwin
import Foundation

enum TerminalSessionTitle {
    static func read(shellPID: pid_t) -> String? {
        if let foreground = foregroundJob(shellPID: shellPID) {
            var name = [UInt8](repeating: 0, count: 256)
            let count = name.withUnsafeMutableBytes {
                proc_name(foreground, $0.baseAddress, UInt32($0.count))
            }
            if count > 0 {
                let command = cleaned(name)
                if !command.isEmpty { return command }
            }
        }

        return workingDirectory(shellPID: shellPID).map { cleaned($0.utf8) }
    }

    static func hasRunningCommand(shellPID: pid_t) -> Bool {
        guard shellPID > 0 else { return false }
        if foregroundJob(shellPID: shellPID) != nil { return true }
        var child: pid_t = 0
        return proc_listchildpids(shellPID, &child, Int32(MemoryLayout<pid_t>.size)) > 0 && child > 0
    }

    private static func foregroundJob(shellPID: pid_t) -> pid_t? {
        guard shellPID > 0 else { return nil }
        var shell = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(shellPID, PROC_PIDTBSDINFO, 0, &shell, size) == size,
              let foreground = pid_t(exactly: shell.e_tpgid), foreground > 0,
              foreground != shellPID, UInt32(foreground) != shell.pbi_pgid else { return nil }
        return foreground
    }

    static func workingDirectory(shellPID: pid_t) -> String? {
        guard shellPID > 0 else { return nil }
        var workingDirectory = proc_vnodepathinfo()
        let directorySize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(shellPID, PROC_PIDVNODEPATHINFO, 0, &workingDirectory, directorySize) == directorySize else {
            return nil
        }
        return withUnsafeBytes(of: workingDirectory.pvi_cdir.vip_path) {
            let path = String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            return path.isEmpty ? nil : path
        }
    }

    static func display(_ title: String, home: String = NSHomeDirectory()) -> String {
        if title == home { return "~" }
        if title.hasPrefix(home + "/") { return "~" + String(title.dropFirst(home.count)) }
        return title
    }

    private static func cleaned(_ bytes: some Collection<UInt8>) -> String {
        let text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        return String(text.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
        })
    }
}
