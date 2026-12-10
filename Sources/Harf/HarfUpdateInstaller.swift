import AppKit
import CryptoKit
import Foundation
import MachO

enum HarfUpdateInstaller {
    private enum Failure: LocalizedError {
        case notWritable
        case download
        case checksum
        case invalidBundle
        case launch

        var errorDescription: String? {
            switch self {
            case .notWritable: "Harf’s app folder is not writable. Download the new version and replace Harf.app manually."
            case .download: "The update could not be downloaded from GitHub. Check your internet connection and try again."
            case .checksum: "The downloaded file didn’t match GitHub’s SHA-256 digest, so Harf left the installed app untouched."
            case .invalidBundle: "The downloaded app failed its bundle or code-signature checks, so Harf left the installed app untouched."
            case .launch: "Harf prepared the update but couldn’t start the installer. The installed app was left untouched."
            }
        }
    }

    @MainActor
    static func install(_ release: HarfUpdater.Release) async throws {
        let target = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let parent = target.deletingLastPathComponent()
        guard target.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: target.path),
              FileManager.default.isWritableFile(atPath: parent.path) else { throw Failure.notWritable }

        let stagedApp = try await Task.detached(priority: .utility) {
            try await prepare(release, in: parent)
        }.value

        let logDirectory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Harf", isDirectory: true)
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let logPath = logDirectory.appendingPathComponent("update.log").path
        let script = #"""
        exec >>"$4" 2>&1
        date
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        work="$(dirname "$2")"
        old="$work/Previous.app"
        if mv "$3" "$old" && mv "$2" "$3"; then
          rm -rf "$old"
        elif [ -d "$old" ] && [ ! -e "$3" ]; then
          if mv "$old" "$3"; then rm -rf "$work"; fi
          exit 1
        else
          rm -rf "$work"
          exit 1
        fi
        rm -rf "$work"
        open "$3"
        """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "harf-update", "\(ProcessInfo.processInfo.processIdentifier)",
                             stagedApp.path, target.path, logPath]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: stagedApp.deletingLastPathComponent())
            throw Failure.launch
        }
        NSApp.terminate(nil)
    }

    private nonisolated static func prepare(_ release: HarfUpdater.Release, in parent: URL) async throws -> URL {
        let work = parent
            .appendingPathComponent(".HarfUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        var prepared = false
        defer { if !prepared { try? FileManager.default.removeItem(at: work) } }

        var request = URLRequest(url: release.archive, timeoutInterval: 90)
        request.setValue("Harf-Updater", forHTTPHeaderField: "User-Agent")
        guard let (download, response) = try? await URLSession.shared.download(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure.download
        }
        let archive = work.appendingPathComponent("Harf.zip")
        try FileManager.default.moveItem(at: download, to: archive)
        let digest = SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        guard digest == release.sha256 else {
            throw Failure.checksum
        }

        guard run("/usr/bin/ditto", ["-x", "-k", archive.path, work.path]) else {
            throw Failure.invalidBundle
        }
        let app = work.appendingPathComponent("Harf.app", isDirectory: true)
        guard let bundle = Bundle(url: app),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) == release.version,
              bundle.executableArchitectures?.contains(NSNumber(value: CPU_TYPE_ARM64)) == true,
              run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) else {
            throw Failure.invalidBundle
        }
        prepared = true
        return app
    }

    @discardableResult
    private nonisolated static func run(_ executable: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
