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
    var confirmRelaunch: (() -> Bool)?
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
        timer.tolerance = 15 * 60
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
            guard let release = try Self.parseRelease(data, current: Self.currentVersion) else {
                available = nil
                if userInitiated { showMessage("Harf is up to date", "You have the latest version, \(Self.currentVersion).") }
                return
            }

            available = release
            if userInitiated {
                onStateChange?()
                confirmUpdate(release)
            }
        } catch {
            if userInitiated { showMessage("Couldn’t check for updates", error.localizedDescription) }
        }
    }

    static func parseRelease(_ data: Data, current: String) throws -> Release? {
        let latest = try JSONDecoder().decode(LatestRelease.self, from: data)
        let version = latest.tag_name.hasPrefix("v") ? String(latest.tag_name.dropFirst()) : latest.tag_name
        guard version.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } && Int($0) != nil
        }) else { throw UpdateFailure.missingVerifiedArchive }
        guard isNewer(version, than: current) else { return nil }

        let assetName = "Harf-\(version)-macOS-arm64.zip"
        guard let asset = latest.assets.first(where: { $0.name == assetName }),
              asset.browser_download_url.absoluteString == "https://github.com/\(repository)/releases/download/\(latest.tag_name)/\(assetName)",
              latest.html_url.absoluteString == "https://github.com/\(repository)/releases/tag/\(latest.tag_name)",
              let digest = asset.digest, digest.hasPrefix("sha256:"),
              digest.dropFirst(7).utf8.count == 64, digest.dropFirst(7).allSatisfy(\.isHexDigit) else {
            throw UpdateFailure.missingVerifiedArchive
        }
        return Release(version: version, page: latest.html_url,
                       archive: asset.browser_download_url,
                       sha256: String(digest.dropFirst("sha256:".count)).lowercased())
    }

    func install(_ release: Release) async {
        guard !isInstalling else { return }
        isInstalling = true
        onStateChange?()
        do {
            guard try await HarfUpdateInstaller.install(release, confirmRelaunch: {
                self.confirmRelaunch?() == true
            }) else {
                isInstalling = false
                onStateChange?()
                return
            }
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
            let digits = version.hasPrefix("v") ? version.dropFirst() : version[...]
            return digits.split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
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
            "Harf couldn’t verify the release version, GitHub URLs or arm64 archive digest. Check the official release page."
        }
    }
}
