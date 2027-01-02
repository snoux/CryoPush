![CryoPush 中文封面](assets/cover-zh.svg)

中文 · [English](README.en.md)

# CryoPush

在 SwiftUI 中注册 APNs、申请权限并处理通知。需要 Swift 6.4，支持 iOS 15+、macOS 13+。内置应用代理和下列示例用于 iOS。macOS 请通过自己的应用代理转发。

## 安装

在 Xcode 的 **File → Add Package Dependencies…** 输入 [https://github.com/snoux/CryoPush.git](https://github.com/snoux/CryoPush.git)，选择 **Exact Version** 和 [1.0.2](https://github.com/snoux/CryoPush/releases/tag/1.0.2)，把 CryoPush 加到应用目标。启用 **Signing & Capabilities → Push Notifications**。静默后台任务另需 **Background Modes → Remote notifications**。

**1.0.2 行为变更**　等待就绪或匹配监听器时，SwiftUI 只保留最新一次通知主体点击。1.0.1 最多暂存 64 次。即使已经调用 `onPushRoute`，新点击仍会替换尚未交给 `onPushTap` 的旧点击。

监听器已就绪且匹配时，`onPushTap` 可以在 `onResponse` 之后、`didReceiveResponse` 返回前执行。需要记录每次操作时，请使用 `onResponse`。

## 通知事件分发

![收到通知时实时广播。点击按响应 ID 去重，等待期间只保留最新一次，交给首个匹配的监听器。](assets/tap-flow-zh.svg)

## 跑通一次点击

用下面代码替换 SwiftUI App 入口。三个示例分别运行，每个目标只保留一个 `@main`。

```swift
import SwiftUI
import CryoPush

@main
@MainActor
struct DemoApp: App {
    @UIApplicationDelegateAdaptor(CryoPushDelegate.self) private var delegate
    @State private var status = "等待操作"

    var body: some Scene {
        WindowGroup {
            VStack {
                Text(status)
                Button("开启通知") {
                    Task {
                        do {
                            let allowed = try await APNsManager.shared.requestAuthorization()
                            status = allowed ? "已授权" : "已拒绝"
                        } catch { status = error.localizedDescription }
                    }
                }
                Button("模拟点击") {
                    APNsManager.shared.didReceiveResponse(["type": "order"])
                }
            }
            .cryoPush()
            .onPushTap(type: "order") { _ in status = "已点击订单" }
        }
    }
}
```

点“模拟点击”，文字应变为“已点击订单”。这只验证本地点击链路。默认代理启动时注册 APNs，按“开启通知”才请求授权。首次注册成功前令牌为空，在应用初始化时设置 `APNsManager.shared.onDeviceToken`，每次回调按业务需要上报 `deviceTokenString`。失败查看 `onRegistrationFailure`。

## 从通知进入订单详情（iOS 16+）

根视图切换 Tab，订单模块替换详情路径。将示例中的 ready 赋值放在恢复账号之后。用顶层字段 `{"type":"order","orderId":"42"}` 测试，点击应进入订单 42。前台接收只更新计数。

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
            Button("开启通知") {
                Task {
                    do { _ = try await APNsManager.shared.requestAuthorization() }
                    catch { print(error.localizedDescription) }
                }
            }
            .tabItem { Label("首页", systemImage: "house") }.tag(0)

            OrdersView()
                .tabItem { Label("订单", systemImage: "list.bullet") }.tag(1)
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
            Text("我的订单 (\(received))")
                .navigationDestination(for: String.self) { id in
                    Text("订单详情 " + id)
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

## 已有应用代理

保留原代理和本地通知策略，合并下列方法，避免同时安装两个代理。默认代理只在通知中心代理为空时安装，远程前台通知请求横幅和声音，本地通知不展示。后台默认返回 `.noData`，有业务请求时应等待结束再返回真实结果。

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

    @State private var message = "正在读取权限"

    var body: some Scene {
        WindowGroup {
            VStack {
                Text(message)
                Button("开启通知") {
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
            .onPushTap { _ in message = "已点击通知" }
            .task { await refresh() }
            .onChange(of: phase) { newPhase in
                if newPhase == .active { Task { await refresh() } }
            }
        }
    }

    private func refresh() async {
        switch await APNsManager.shared.authorizationStatus() {
        case .notDetermined: message = "尚未申请"
        case .denied: message = "请在系统设置中开启通知"
        case .authorized: message = "已授权"
        case .provisional: message = "已临时授权"
        case .ephemeral: message = "已短期授权"
        @unknown default: message = "未知状态"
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

## 排查

- 没有弹窗时查询 `authorizationStatus()`。拒绝后引导用户到系统设置。注册与展示权限相互独立。
- 点击丢失时核对代理、顶层 type 和修饰符顺序。单个稳定根视图使用 `.cryoPush().pushReady(ready)`，默认就绪。监听随 onAppear 和 onDisappear 生效。实时接收可多播，不补发。
- 冷启动先暂存，onPushRoute 选模块，首个匹配的 onPushTap 消费主体点击。其他字段用 `.onPushTap(where: { $0.userInfo["kind"] as? Int == 3 })`。回复和自定义操作走 onResponse，避免双重跳转。
- 手动转发同次点击请复用 responseID。原始回调每次执行，每个原始回调只有一个槽位。SwiftUI 只用最近 64 个标识去重。各窗口共用暂存，退出进程后清空。切换账号调用 `clearPendingTaps()`。
- 角标用 `try await APNsManager.shared.setBadgeCount(5)` 和 `try await APNsManager.shared.clearBadge()`。iOS 15 同步写入无法报告错误。

在包根目录运行 `swift test`。在 Xcode 选择 iOS 模拟器运行 Product → Test，使用 Product → Build Documentation 查看 DocC。
