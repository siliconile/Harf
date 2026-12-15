import AppKit

struct TerminalFileLink: Equatable {
    let file: URL
    let suffix: String

    // Called only for detected paths admitted by SwiftTerm's local resolver.
    init?(_ link: String, directory: String?) {
        var path = (link as NSString).expandingTildeInPath
        guard !path.isEmpty else { return nil }
        if !path.hasPrefix("/") {
            guard let directory, directory.hasPrefix("/") else { return nil }
            path = (directory as NSString).appendingPathComponent(path)
        }
        // A literal filename containing colons takes priority over coordinates.
        if !FileManager.default.fileExists(atPath: path),
           let range = path.range(of: #":[0-9]+(?::[0-9]+)?$"#, options: .regularExpression) {
            suffix = String(path[range])
            path.removeSubrange(range)
        } else {
            suffix = ""
        }
        file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
    }

    func editorURL(scheme: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "file"
        components.path = file.path + suffix
        return components.url
    }

    @MainActor
    func open() {
        let workspace = NSWorkspace.shared
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .contentTypeKey])
        else { NSSound.beep(); return }
        if values.isDirectory == true {
            workspace.open(file)
            return
        }
        guard values.isRegularFile == true else { NSSound.beep(); return }
        if suffix.isEmpty && values.contentType?.conforms(to: .text) != true {
            workspace.open(file)
            return
        }
        for (id, scheme) in [("com.microsoft.VSCode", "vscode"), ("com.todesktop.230313mzl4w4u92", "cursor")] {
            if let app = workspace.urlForApplication(withBundleIdentifier: id),
               let url = editorURL(scheme: scheme) {
                workspace.open([url], withApplicationAt: app, configuration: .init()) { _, error in
                    if error != nil { Task { @MainActor in NSSound.beep() } }
                }
                return
            }
        }
        workspace.open(file)
    }
}
