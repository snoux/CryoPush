![CryoPush — NATIVE APNs SDK](./assets/cover.svg)

# CryoPush

纯 Swift 的 Apple 远程通知客户端，零第三方依赖。保留 Swift 6.4 包配置，支持 iOS 15+ 和 macOS 13+。界面示例使用 SwiftUI，iOS 的系统注册与代理桥接使用 UIKit，macOS 注册使用 AppKit。包内没有界面、代理替换、网络层或持久化。

## SwiftUI 接入（iOS）

1. 在 Xcode 中选择 **File → Add Package Dependencies…**，粘贴 [https://github.com/snoux/CryoPush.git](https://github.com/snoux/CryoPush.git)。
2. 将 **Dependency Rule** 设为 **Up to Next Major Version**，起始版本填 `1.0.0`。如需固定版本，选择 **Exact Version** 并填写 `1.0.0`。
3. 点击 **Add Package**，将 `CryoPush` 产品添加到应用目标，在 Swift 文件中使用 `import CryoPush`。
4. 在 **Signing & Capabilities** 中添加 **Push Notifications**，确认签名包含对应环境的推送权限。如需后台静默通知，再启用 **Background Modes → Remote notifications**。

### 多页面跳转（示例使用 iOS 16+ 的 NavigationStack）

没有现成应用代理时，显式安装 CryoPushDelegate 即可自动注册 APNs。它仅在通知中心代理为空时安装自己，前台远程通知默认显示横幅并播放声音。已有代理、本地通知展示或自定义后台任务请使用下方手动接入方式。

以下示例约定顶层字段为 `{"type":"order","orderId":"42"}`。根视图只切换模块，订单模块维护自己的详情路径。应用登录状态、订单访问权限和字段校验由业务层负责。

```swift
import SwiftUI
import CryoPush

/// 应用入口。与下方手动代理示例二选一。
@main
@MainActor
struct ShopApp: App {
    /// 由 SwiftUI 创建并持有默认代理。
    @UIApplicationDelegateAdaptor(CryoPushDelegate.self) private var delegate

    /// 加载首页和业务模块。
    var body: some Scene {
        WindowGroup { ShopRoot() }
    }
}

/// 全局只决定应打开哪个模块。
struct ShopRoot: View {
    /// 0 对应首页，1 对应订单。
    @State private var tab = 0
    /// 恢复账号并建立导航容器后再打开交付开关。
    @State private var ready = false

    /// 系统注册和用户主动授权分开进行。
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
            // 在此等待实际的登录状态恢复等初始化任务。
            ready = true
        }
    }
}

/// 将监听挂在导航容器上，进入详情后仍能处理下一次订单点击。
struct OrdersView: View {
    /// 当前订单详情路径。
    @State private var path: [String] = []

    /// 直接替换详情路径，避免反复叠加相同页面。
    var body: some View {
        NavigationStack(path: $path) {
            Text("我的订单")
                .navigationDestination(for: String.self) { id in
                    Text("订单详情 " + id)
                }
        }
        .onPushTap(type: "order") { notification in
            guard let id = notification.userInfo["orderId"] as? String, !id.isEmpty else { return }
            path = [id]
        }
        .onPushReceive(where: { $0.type == "order" }) { _ in
            // 刷新可见页面的数据，不在接收时跳转。
        }
    }
}
```

### 交付规则

- 在单个稳定根视图安装一次 `.cryoPush()`，可在它后面加 `.pushReady(ready)`，默认就绪。开关只控制点击。共享队列按进程工作，不区分多个窗口。
- 冷启动先暂存点击。就绪后先调用唯一的 `.onPushRoute`，再由首个匹配的可见 `.onPushTap` 消费。每次点击只分发一次，目标页尚未出现时继续等待。未匹配项不阻塞后续点击，多次切换 Tab 时以实际出现的页面为准。
- 其他字段可用 `.onPushTap(where: { $0.userInfo["kind"] as? Int == 3 }) { notification in ... }`。匹配条件应无副作用。进入处理闭包即消费，若登录未完成请提前暂停交付。账号切换时用 `APNsManager.shared.clearPendingTaps()` 清空队列。
- 监听范围由 SwiftUI 的 onAppear 和 onDisappear 决定。自定义容器仅改变透明度不会注销监听。实时接收可多播，不补发。点击只处理通知主体，自定义操作、回复和关闭走管理器的 onResponse。
- 内存最多保留最近 64 条待处理点击，超出丢弃最早项，进程退出后清空。默认代理按请求标识与投递时间对最近 64 个响应去重。手动代理可传入稳定的 responseID，原始 onResponse 每次都会调用。避免在两个入口重复跳转。
- 可在应用初始化时设置 APNsManager.shared.onDeviceToken 和 onRegistrationFailure。默认代理不主动弹授权框。

### 已有 AppDelegate 的手动接入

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

- 所有管理器操作均在主执行器执行。默认使用共享实例，也可以自行持有一个 APNsManager。管理器的每个原始回调只有一个槽位，重复赋值会替换原处理器。闭包持有业务对象时注意循环引用。
- 每次启动都注册。授权结果与 APNs 注册结果独立，重启后令牌初始为空。注册失败保留最近一次成功值，该值不能证明当前注册有效。相同令牌会再次回调，账号绑定、解绑和重试由应用处理。参阅 [Apple 注册指南](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns)。
- 接收事件与用户操作分开转发。系统展示后台通知时，应用可能只收到之后的操作事件。应用负责校验载荷、去重和路由。回调为同步调用，若业务需要后台执行时间，请在应用代理中等待实际工作结束后返回。
- 在可抛错的异步上下文调用 `try await APNsManager.shared.setBadgeCount(5)` 或 `try await APNsManager.shared.clearBadge()`。负数按零处理。iOS 15 使用同步系统属性，无法回传写入错误。角标显示受系统设置影响。

## 本地验证

在包根目录运行 `swift test`。在 Xcode 中选择 CryoPush 和 iOS 模拟器，使用 Product → Test 运行同一组用例，使用 Product → Build Documentation 生成 DocC。测试不申请真实权限、不注册设备、不发送推送。
