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
    static func install(_ release: HarfUpdater.Release, confirmRelaunch: () -> Bool) async throws -> Bool {
        let target = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let parent = target.deletingLastPathComponent()
        guard target.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: target.path),
              FileManager.default.isWritableFile(atPath: parent.path) else { throw Failure.notWritable }

        let (work, stagedApp) = try await Task.detached(priority: .utility) {
            try await prepare(release, in: parent)
        }.value

        guard confirmRelaunch() else {
            try? FileManager.default.removeItem(at: work)
            return false
        }

        let logDirectory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Harf", isDirectory: true)
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let logPath = logDirectory.appendingPathComponent("update.log").path
        let script = #"""
        PATH=/usr/bin:/bin
        export PATH
        if [ -w "$(dirname "$5")" ] && [ ! -L "$5" ]; then
          exec >>"$5" 2>&1
          date
        fi
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        work="$4"
        old="$work/Previous.app"
        [ -d "$3" ] && [ ! -L "$3" ] && [ ! -e "$old" ] || exit 1
        mv "$3" "$old" || exit 1
        if ! mv "$2" "$3"; then
          if [ ! -e "$3" ] && mv "$old" "$3"; then rm -rf "$work"; fi
          exit 1
        fi
        if ! open "$3"; then
          if mv "$3" "$2" && mv "$old" "$3"; then open "$3"; fi
          exit 1
        fi
        rm -rf "$work"
        """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "harf-update", "\(ProcessInfo.processInfo.processIdentifier)",
                             stagedApp.path, target.path, work.path, logPath]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw Failure.launch
        }
    }

    private nonisolated static func prepare(_ release: HarfUpdater.Release, in parent: URL) async throws -> (work: URL, app: URL) {
        let work = parent
            .appendingPathComponent(".HarfUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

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
        guard try sha256(of: archive) == release.sha256 else {
            throw Failure.checksum
        }

        let payload = work.appendingPathComponent("Payload", isDirectory: true)
        guard run("/usr/bin/ditto", ["-x", "-k", archive.path, payload.path]) else {
            throw Failure.invalidBundle
        }
        let app = payload.appendingPathComponent("Harf.app", isDirectory: true)
        guard app.resolvingSymlinksInPath().path == app.path,
              let bundle = Bundle(url: app),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) == release.version,
              bundle.executableArchitectures?.contains(NSNumber(value: CPU_TYPE_ARM64)) == true,
              run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) else {
            throw Failure.invalidBundle
        }
        prepared = true
        return (work, app)
    }

    static func sha256(of archive: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: archive)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize()
            .map { String(format: "%02x", $0) }.joined()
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
