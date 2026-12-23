#if os(iOS)
import UIKit
import UserNotifications

/// 可选的 iOS 应用代理。仅在应用没有现有通知代理时通过 UIApplicationDelegateAdaptor 显式安装。
/// 启动时注册 APNs，不申请展示权限。需要自定义前台策略或后台任务时请使用自己的代理。
@MainActor
public final class CryoPushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// 由 SwiftUI 创建系统回调桥接对象。
    public override init() { super.init() }

    /// 在启动结束前绑定事件，确保冷启动时能接收通知操作。
    /// - Parameters:
    ///   - application: 当前应用。
    ///   - launchOptions: 系统启动信息。
    /// - Returns: 是否完成启动。
    public func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let push = APNsManager.shared
        if UNUserNotificationCenter.current().delegate == nil {
            UNUserNotificationCenter.current().delegate = self
        }
        push.registerForRemoteNotifications()
        return true
    }

    /// 转发注册成功和后续令牌变化。
    /// - Parameters:
    ///   - application: 当前应用。
    ///   - deviceToken: 系统提供的原始令牌。
    public func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        APNsManager.shared.didRegister(deviceToken: deviceToken)
    }

    /// 转发注册失败。
    /// - Parameters:
    ///   - application: 当前应用。
    ///   - error: 系统注册错误。
    public func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        APNsManager.shared.didFailToRegister(error: error)
    }

    /// 仅转发远程通知，默认在前台显示横幅并播放声音。
    /// - Parameters:
    ///   - center: 当前通知中心。
    ///   - notification: 即将展示的通知。
    /// - Returns: 应用选择的前台展示方式。
    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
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
    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard request.trigger is UNPushNotificationTrigger else { return }
        let data = Self.snapshot(request.content.userInfo)
        let action = response.actionIdentifier
        /// 同一请求标识可复用，结合系统投递时间区分不同通知。
        let responseID = request.identifier + "/" + String(response.notification.date.timeIntervalSince1970.bitPattern)
        let text = (response as? UNTextInputNotificationResponse)?.userText
        await MainActor.run {
            if let info = Self.payload(data) {
                APNsManager.shared.didReceiveResponse(info, actionIdentifier: action, userText: text, responseID: responseID)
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

    /// 转发后台消息。默认没有获取新数据，实际应用应等待业务操作完成。
    /// - Parameters:
    ///   - application: 当前应用。
    ///   - userInfo: 远程通知载荷。
    /// - Returns: 本次后台获取的实际结果。
    public func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        APNsManager.shared.didReceiveRemoteNotification(userInfo)
        return .noData
    }
}
#endif
