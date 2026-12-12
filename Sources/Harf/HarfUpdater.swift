import AppKit
import Foundation

@MainActor
final class HarfUpdater {
    static let repository = "siliconile/Harf"
    static let automaticChecksPreference = "HarfAutomaticallyCheckForUpdates"

    struct Release: Equatable {
        let version: String
        let page: URL
        let archive: URL
        let sha256: String
    }

    private struct LatestRelease: Decodable {
        let tag_name: String
        let html_url: URL
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
        let digest: String?
    }

    private(set) var available: Release?
    private(set) var isChecking = false
    private(set) var isInstalling = false
    private(set) var isRelaunching = false
    var onStateChange: (() -> Void)?

    private var timer: Timer?
    private var startupCheck: Task<Void, Never>?

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    init() {
        UserDefaults.standard.register(defaults: [Self.automaticChecksPreference: true])
    }

    func startAutomaticChecks() {
        stopAutomaticChecks()
        guard UserDefaults.standard.bool(forKey: Self.automaticChecksPreference) else { return }

        startupCheck = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.check(userInitiated: false)
        }

        let timer = Timer(timeInterval: 24 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.check(userInitiated: false) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopAutomaticChecks() {
        startupCheck?.cancel()
        startupCheck = nil
        timer?.invalidate()
        timer = nil
    }

    func check(userInitiated: Bool) async {
        guard !isChecking, !isInstalling else { return }
        isChecking = true
        onStateChange?()
        defer {
            isChecking = false
            onStateChange?()
        }

        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Harf-Updater", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let latest = try JSONDecoder().decode(LatestRelease.self, from: data)
            let version = latest.tag_name.hasPrefix("v") ? String(latest.tag_name.dropFirst()) : latest.tag_name
            guard Self.isNewer(version, than: Self.currentVersion) else {
                available = nil
                if userInitiated { showMessage("Harf is up to date", "You have the latest version, \(Self.currentVersion).") }
                return
            }

            let assetName = "Harf-\(version)-macOS-arm64.zip"
            guard let asset = latest.assets.first(where: { $0.name == assetName }),
                  let digest = asset.digest, digest.hasPrefix("sha256:"),
                  digest.dropFirst("sha256:".count).count == 64 else {
                throw UpdateFailure.missingVerifiedArchive
            }
            let release = Release(version: version, page: latest.html_url,
                                  archive: asset.browser_download_url,
                                  sha256: String(digest.dropFirst("sha256:".count)).lowercased())
            available = release
            if userInitiated {
                onStateChange?()
                confirmUpdate(release)
            }
        } catch {
            if userInitiated { showMessage("Couldn’t check for updates", error.localizedDescription) }
        }
    }

    func install(_ release: Release) async {
        guard !isInstalling else { return }
        isInstalling = true
        onStateChange?()
        do {
            try await HarfUpdateInstaller.install(release)
            isRelaunching = true
            NSApp.terminate(nil)
        } catch {
            isInstalling = false
            onStateChange?()
            showMessage("Harf couldn’t install the update", error.localizedDescription, release: release)
        }
    }

    nonisolated static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        func numbers(_ version: String) -> [Int] {
            version.split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        let left = numbers(lhs), right = numbers(rhs)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l > r }
        }
        return false
    }

    private func confirmUpdate(_ release: Release) {
        let alert = NSAlert()
        alert.messageText = "Harf \(release.version) is available"
        alert.informativeText = "You have version \(Self.currentVersion). Harf will quit and reopen to finish updating."
        alert.addButton(withTitle: "Update Now")
        alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await install(release) }
    }

    private func showMessage(_ title: String, _ detail: String, release: Release? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: release == nil ? "OK" : "Open Release Page")
        if release != nil { alert.addButton(withTitle: "Cancel") }
        if alert.runModal() == .alertFirstButtonReturn, let release {
            NSWorkspace.shared.open(release.page)
        }
    }

    private enum UpdateFailure: LocalizedError {
        case missingVerifiedArchive
        var errorDescription: String? {
            "This GitHub release has no arm64 app archive with a SHA-256 digest. Download the release manually instead."
        }
    }
}
