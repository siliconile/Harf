import Foundation

struct ShellLaunch {
    let arguments: [String]
    let environment: [String]

    // The signed app carries its own resources. SwiftPM supplies a separate bundle for swift run/test.
    static let directory: URL? = {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return bundle.url(forResource: "ShellIntegration", withExtension: nil)
    }()

    init(executable: String, inherited: [String: String], directory: URL? = Self.directory) {
        var variables = inherited
        var args: [String] = []
        let shell = URL(fileURLWithPath: executable).lastPathComponent
        if let directory, inherited["HARF_SHELL_INTEGRATION"] != "0",
           FileManager.default.isReadableFile(atPath: directory.appendingPathComponent("harf." + shell).path) {
            switch shell {
            case "zsh":
                let startup = directory.appendingPathComponent("zsh")
                if FileManager.default.isReadableFile(atPath: startup.appendingPathComponent(".zshenv").path),
                   inherited["ZDOTDIR"] != startup.path {
                    variables["HARF_ORIGINAL_ZDOTDIR"] = inherited["ZDOTDIR"]
                    variables["ZDOTDIR"] = startup.path
                }
            case "bash":
                let startup = directory.appendingPathComponent("start.bash")
                if FileManager.default.isReadableFile(atPath: startup.path) {
                    variables["HARF_BASH_START"] = startup.path
                    variables["PROMPT_COMMAND"] = (inherited["PROMPT_COMMAND"] ?? "") + "\n" + #"__harf_debug=$(trap -p DEBUG); builtin source "$HARF_BASH_START""#
                }
            case "fish":
                let path = directory.appendingPathComponent("harf.fish").path
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "'", with: "\\'")
                args = ["--init-command", "source '\(path)'"]
            default:
                break
            }
        }
        arguments = args
        environment = shellEnvironment(from: variables)
    }
}
