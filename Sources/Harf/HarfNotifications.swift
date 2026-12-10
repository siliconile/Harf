import Foundation
import UserNotifications

@MainActor
final class HarfNotifications: NSObject, UNUserNotificationCenterDelegate {
    private let preferenceKey = "HarfBackgroundNotifications"
    var enabled: Bool { UserDefaults.standard.bool(forKey: preferenceKey) }
    private var lastMessage: ContinuousClock.Instant?

    func restorePresentationDelegate() {
        if enabled, Bundle.main.bundleURL.pathExtension == "app" {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func setEnabled(_ requested: Bool) async throws -> Bool {
        guard requested else {
            UserDefaults.standard.set(false, forKey: preferenceKey)
            return false
        }

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let granted = try await center.requestAuthorization(options: [.alert, .sound])
        UserDefaults.standard.set(granted, forKey: preferenceKey)
        return granted
    }

    func post(title: String, body: String, tabNumber: Int) {
        guard enabled, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let now = ContinuousClock.now
        if let lastMessage, now - lastMessage < .seconds(3) { return }
        lastMessage = now

        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? "Harf · Terminal \(tabNumber)" : String(title.prefix(120))
        content.body = String(body.prefix(400))
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { NSLog("Harf notification: %@", error.localizedDescription) }
        }
    }
}
