![CryoPush cover](assets/cover.svg)

[中文](README.md) · English

# CryoPush

Register with APNs, request permission and handle notifications in SwiftUI. Requires Swift 6.4 and iOS 15+ or macOS 13+. The built-in app delegate and examples target iOS. On macOS, forward callbacks from your app delegate.

## Install

In Xcode, choose **File → Add Package Dependencies…**, enter [https://github.com/snoux/CryoPush.git](https://github.com/snoux/CryoPush.git), select **Exact Version** [1.0.2](https://github.com/snoux/CryoPush/releases/tag/1.0.2) and link CryoPush to the app target. Enable **Signing & Capabilities → Push Notifications**. For silent background work also enable **Background Modes → Remote notifications**.

**Delivery change in 1.0.2**　SwiftUI keeps only the latest body tap while waiting for readiness or a matching listener. Version 1.0.1 buffered up to 64 taps. Even after `onPushRoute`, a new tap replaces any tap that has yet to reach `onPushTap`.

When a matching listener is ready, `onPushTap` can run after `onResponse` and before `didReceiveResponse` returns. Use `onResponse` to observe every action.

## Notification delivery

![Live receipts broadcast immediately. SwiftUI deduplicates taps by response ID and delivers only the latest pending tap to the first match.](assets/tap-flow-en.svg)

## Handle a tap

Replace your SwiftUI app entry point with this example. Run each example separately with one `@main` per target.

```swift
import SwiftUI
import CryoPush

@main
@MainActor
struct DemoApp: App {
    @UIApplicationDelegateAdaptor(CryoPushDelegate.self) private var delegate
    @State private var status = "Ready"

    var body: some Scene {
        WindowGroup {
            VStack {
                Text(status)
                Button("Enable notifications") {
                    Task {
                        do {
                            let allowed = try await APNsManager.shared.requestAuthorization()
                            status = allowed ? "Authorized" : "Denied"
                        } catch { status = error.localizedDescription }
                    }
                }
                Button("Simulate tap") {
                    APNsManager.shared.didReceiveResponse(["type": "order"])
                }
            }
            .cryoPush()
            .onPushTap(type: "order") { _ in status = "Order tapped" }
        }
    }
}
```

Select **Simulate tap** to see **Order tapped**. This exercises local routing only. Launch starts APNs registration. **Enable notifications** requests permission. The token is nil until registration succeeds. Set `APNsManager.shared.onDeviceToken` during app initialization and upload `deviceTokenString` as needed on each callback. Handle failures in `onRegistrationFailure`.

## Open an order from a notification (iOS 16+)

The root selects a tab and the orders module replaces its detail path. Set ready after restoring the session. Test with top-level fields `{"type":"order","orderId":"42"}`. Tapping opens order 42. Foreground delivery only updates the counter.

```swift
import SwiftUI
import CryoPush

@main
@MainActor
struct ShopApp: App {
    @UIApplicationDelegateAdaptor(CryoPushDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup { ShopRoot() }
    }
}

struct ShopRoot: View {
    @State private var tab = 0
    @State private var ready = false

    var body: some View {
        TabView(selection: $tab) {
            Button("Enable notifications") {
                Task {
                    do { _ = try await APNsManager.shared.requestAuthorization() }
                    catch { print(error.localizedDescription) }
                }
            }
            .tabItem { Label("Home", systemImage: "house") }.tag(0)

            OrdersView()
                .tabItem { Label("Orders", systemImage: "list.bullet") }.tag(1)
        }
        .cryoPush()
        .pushReady(ready)
        .onPushRoute { notification in
            if notification.type == "order" { tab = 1 }
        }
        .task {
            ready = true
        }
    }
}

struct OrdersView: View {
    @State private var received = 0
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            Text("My orders (\(received))")
                .navigationDestination(for: String.self) { id in
                    Text("Order details " + id)
                }
        }
        .onPushTap(type: "order") { notification in
            guard let id = notification.userInfo["orderId"] as? String, !id.isEmpty else { return }
            path = [id]
        }
        .onPushReceive(where: { $0.type == "order" }) { _ in
            received += 1
        }
    }
}
```

## Keep your existing delegate

Merge the callbacks into your delegate and preserve local notification behavior. Install only one delegate. The built-in bridge installs only when the center has no delegate. It requests a banner and sound for foreground pushes and suppresses local presentation. Background delivery returns `.noData` by default. Await actual work and return its result in your own implementation.

```swift
import SwiftUI
import UIKit
import UserNotifications
import CryoPush

@main
@MainActor
struct PushExampleApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var delegate

    @Environment(\.scenePhase) private var phase

    @State private var message = "Checking permissions"

    var body: some Scene {
        WindowGroup {
            VStack {
                Text(message)
                Button("Enable notifications") {
                    Task {
                        do {
                            _ = try await APNsManager.shared.requestAuthorization()
                            await refresh()
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                }
            }
            .cryoPush()
            .onPushTap { _ in message = "Notification tapped" }
            .task { await refresh() }
            .onChange(of: phase) { newPhase in
                if newPhase == .active { Task { await refresh() } }
            }
        }
    }

    private func refresh() async {
        switch await APNsManager.shared.authorizationStatus() {
        case .notDetermined: message = "Not determined"
        case .denied: message = "Enable notifications in Settings"
        case .authorized: message = "Authorized"
        case .provisional: message = "Provisional"
        case .ephemeral: message = "Ephemeral"
        @unknown default: message = "Unknown"
        }
    }
}

@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let push = APNsManager.shared
        push.onRegistrationFailure = { print($0.localizedDescription) }
        UNUserNotificationCenter.current().delegate = self
        push.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        APNsManager.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        APNsManager.shared.didFailToRegister(error: error)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let request = notification.request
        guard request.trigger is UNPushNotificationTrigger else { return [] }
        let data = Self.snapshot(request.content.userInfo)
        await MainActor.run {
            if let info = Self.payload(data) {
                APNsManager.shared.didReceiveRemoteNotification(info)
            }
        }
        return [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard request.trigger is UNPushNotificationTrigger else { return }
        let data = Self.snapshot(request.content.userInfo)
        let id = request.identifier + "/" + String(response.notification.date.timeIntervalSince1970.bitPattern)
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        await MainActor.run {
            if let info = Self.payload(data) {
                APNsManager.shared.didReceiveResponse(info, actionIdentifier: action, userText: text, responseID: id)
            }
        }
    }

    private nonisolated static func snapshot(_ info: [AnyHashable: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(info) else { return nil }
        return try? JSONSerialization.data(withJSONObject: info)
    }

    private static func payload(_ data: Data?) -> [AnyHashable: Any]? {
        guard let data else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [AnyHashable: Any]
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        APNsManager.shared.didReceiveRemoteNotification(userInfo)
        return .noData
    }
}
```

## Troubleshoot

- No prompt? Check `authorizationStatus()` and direct users to Settings after denial. Registration is independent of presentation permission.
- Missing tap? Check forwarding, the top-level type and modifier order. Use `.cryoPush().pushReady(ready)` on one stable root. Readiness defaults to true. Subscriptions follow onAppear and onDisappear. Live receipts broadcast without replay.
- Cold-start taps wait for readiness. onPushRoute selects the module and the first matching onPushTap consumes the default action. For other schemas use `.onPushTap(where: { $0.userInfo["kind"] as? Int == 3 })`. Handle replies and custom actions in onResponse. Avoid navigating twice.
- Reuse responseID across delivery paths. Raw callbacks run each time, with one handler per property. SwiftUI uses the last 64 IDs only for deduplication. Windows share pending state, which resets on termination. Call `clearPendingTaps()` when switching accounts.
- Use `try await APNsManager.shared.setBadgeCount(5)` and `try await APNsManager.shared.clearBadge()`. The synchronous iOS 15 setter cannot report errors.

Run `swift test` at the package root. In Xcode choose an iOS simulator for Product → Test and use Product → Build Documentation for DocC.
