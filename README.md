# CryoPush

纯 Swift 的 Apple 远程通知客户端，零第三方依赖。保留 Swift 6.4 包配置，支持 iOS 15+ 和 macOS 13+。界面示例使用 SwiftUI，iOS 的系统注册与代理桥接使用 UIKit，macOS 注册使用 AppKit。包内没有界面、代理替换、网络层或持久化。

## SwiftUI 接入（iOS）

在 Xcode 中添加本地 Swift Package，将 CryoPush 产品链接到应用目标。在 Signing & Capabilities 中添加 Push Notifications，确认签名包含对应环境的推送权限。仅需要后台静默通知时才需额外启用 Background Modes → Remote notifications。

以下代码可以作为独立示例入口。已有应用请合并到原来的 App 和代理中，保留原有通知中心代理、其他消息处理与展示策略。示例中的回调留给应用实现。

```swift
import SwiftUI
import UIKit
import UserNotifications
import CryoPush

/// 使用 SwiftUI 生命周期的应用入口。
@main
@MainActor
struct PushExampleApp: App {
    /// 由 SwiftUI 持有应用代理，负责接收系统事件。
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var delegate

    /// 用于从系统设置返回时更新权限状态。
    @Environment(\.scenePhase) private var phase

    /// 当前权限及错误提示。
    @State private var message = "正在读取权限"

    /// 用户主动申请权限，注册操作由启动回调独立发起。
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
            .task { await refresh() }
            .onChange(of: phase) { newPhase in
                if newPhase == .active { Task { await refresh() } }
            }
        }
    }

    /// 重新读取权限，避免依赖上次请求结果。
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

/// 仅由宿主应用安装的系统回调桥接。
@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// 在启动结束前绑定事件，确保冷启动时能接收通知操作。
    /// - Parameters:
    ///   - application: 当前应用。
    ///   - launchOptions: 系统启动信息。
    /// - Returns: 是否完成启动。
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let push = APNsManager.shared
        push.onDeviceToken = { token in
            // 由 App 按登录状态上报 token，十六进制可读取 APNsManager.shared.deviceTokenString。
        }
        push.onRegistrationFailure = { error in
            // 由 App 处理注册错误及重试。
        }
        push.onReceive = { info in
            // 按业务消息标识去重并更新数据。
        }
        push.onResponse = { info, action, text in
            // 区分默认点击、自定义操作及取消，待导航就绪后处理。
        }
        UNUserNotificationCenter.current().delegate = self
        push.registerForRemoteNotifications()
        return true
    }

    /// 转发注册成功和后续令牌变化。
    /// - Parameters:
    ///   - application: 当前应用。
    ///   - deviceToken: 系统提供的原始令牌。
    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        APNsManager.shared.didRegister(deviceToken: deviceToken)
    }

    /// 转发注册失败。
    /// - Parameters:
    ///   - application: 当前应用。
    ///   - error: 系统注册错误。
    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        APNsManager.shared.didFailToRegister(error: error)
    }

    /// 仅转发远程通知，示例在前台显示横幅并播放声音。
    /// - Parameters:
    ///   - center: 当前通知中心。
    ///   - notification: 即将展示的通知。
    /// - Returns: 应用选择的前台展示方式。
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

    /// 转发远程通知操作，保留回复文本。
    /// - Parameters:
    ///   - center: 当前通知中心。
    ///   - response: 用户操作及对应通知。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard request.trigger is UNPushNotificationTrigger else { return }
        let data = Self.snapshot(request.content.userInfo)
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        await MainActor.run {
            if let info = Self.payload(data) {
                APNsManager.shared.didReceiveResponse(info, actionIdentifier: action, userText: text)
            }
        }
    }

    /// 仅复制合法 JSON，避免扩展添加的非 JSON 对象引发序列化异常。
    /// - Parameter info: 通知内容中的字典。
    /// - Returns: 可跨执行器传递的数据，转换失败返回 nil。
    private nonisolated static func snapshot(_ info: [AnyHashable: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(info) else { return nil }
        return try? JSONSerialization.data(withJSONObject: info)
    }

    /// 在主执行器还原 APNs JSON，避免跨执行器传递非 Sendable 的系统对象。
    /// - Parameter data: 从远程通知复制的 JSON 字节。
    /// - Returns: 原始载荷字典，无法解析时忽略本次转发。
    private static func payload(_ data: Data?) -> [AnyHashable: Any]? {
        guard let data else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [AnyHashable: Any]
    }

    /// 转发后台消息。示例没有获取新数据，实际应用应等待业务操作完成。
    /// - Parameters:
    ///   - application: 当前应用。
    ///   - userInfo: 远程通知载荷。
    /// - Returns: 本次后台获取的实际结果。
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        APNsManager.shared.didReceiveRemoteNotification(userInfo)
        return .noData
    }
}
```

## 使用约定

- 所有管理器操作均在主执行器执行。默认使用共享实例，也可以自行持有一个 APNsManager。每个回调只有一个槽位，重复赋值会替换原处理器。闭包持有业务对象时注意循环引用。
- 每次启动都注册。授权结果与 APNs 注册结果独立，重启后令牌初始为空。注册失败保留最近一次成功值，该值不能证明当前注册有效。相同令牌会再次回调，账号绑定、解绑和重试由应用处理。参阅 [Apple 注册指南](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns)。
- 接收事件与用户操作分开转发。系统展示后台通知时，应用可能只收到之后的操作事件。应用负责校验载荷、去重和路由。回调为同步调用，若业务需要后台执行时间，请在应用代理中等待实际工作结束后返回。
- 在可抛错的异步上下文调用 `try await APNsManager.shared.setBadgeCount(5)` 或 `try await APNsManager.shared.clearBadge()`。负数按零处理。iOS 15 使用同步系统属性，无法回传写入错误。角标显示受系统设置影响。

## 本地验证

在包根目录运行 `swift test`。在 Xcode 中选择 CryoPush 和 iOS 模拟器，使用 Product → Test 运行同一组用例，使用 Product → Build Documentation 生成 DocC。测试不申请真实权限、不注册设备、不发送推送。
