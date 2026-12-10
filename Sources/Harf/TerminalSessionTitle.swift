import Darwin
import Foundation

enum TerminalSessionTitle {
    static func read(shellPID: pid_t) -> String? {
        guard shellPID > 0 else { return nil }
        var shell = proc_bsdinfo()
        let shellSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(shellPID, PROC_PIDTBSDINFO, 0, &shell, shellSize) == shellSize else {
            return nil
        }

        if let foreground = pid_t(exactly: shell.e_tpgid), foreground > 0,
           foreground != shellPID, UInt32(foreground) != shell.pbi_pgid {
            var name = [UInt8](repeating: 0, count: 256)
            let count = name.withUnsafeMutableBytes {
                proc_name(foreground, $0.baseAddress, UInt32($0.count))
            }
            if count > 0 {
                let command = cleaned(name)
                if !command.isEmpty { return command }
            }
        }

        var workingDirectory = proc_vnodepathinfo()
        let directorySize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(shellPID, PROC_PIDVNODEPATHINFO, 0, &workingDirectory, directorySize) == directorySize else {
            return nil
        }
        return withUnsafeBytes(of: workingDirectory.pvi_cdir.vip_path) {
            let path = cleaned($0)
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
