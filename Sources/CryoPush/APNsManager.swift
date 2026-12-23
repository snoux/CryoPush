import Foundation
import UserNotifications

/// 在主执行器上管理 APNs 注册、通知权限、消息转发与应用角标。
///
/// 由应用持有实例并转发系统回调。管理器不安装代理、不持久化令牌，也不执行网络请求。
@MainActor
public final class APNsManager {
    /// 供应用入口与多个 SwiftUI 场景共用的进程内实例。
    public static let shared = APNsManager()

    /// 最近一次注册成功的原始令牌。首次成功之前为 nil，注册失败不会覆盖上次成功值。
    public private(set) var deviceToken: Data?

    /// 当前令牌的小写十六进制表示，每字节两位，保留前导零。未注册成功时为 nil。
    public var deviceTokenString: String? {
        deviceToken?.map { String(format: "%02x", $0) }.joined()
    }

    /// 每次注册成功时同步调用，传入最新的原始令牌，包含相同值的重复回调。
    public var onDeviceToken: (@MainActor (Data) -> Void)?

    /// 注册失败时同步传入系统错误，重试时机由应用决定。
    public var onRegistrationFailure: (@MainActor (any Error) -> Void)?

    /// 收到远程通知时同步传入完整载荷，前台展示与后台任务完成状态由应用决定。
    public var onReceive: (@MainActor ([AnyHashable: Any]) -> Void)?

    /// 用户响应通知时依次传入完整载荷、系统或自定义操作标识、可选的文本回复。
    public var onResponse: (@MainActor ([AnyHashable: Any], String, String?) -> Void)?

    /// SwiftUI 事件队列，与传统单回调并行工作。
    let events = PushEvents()

    /// 注销或切换账号时移除未消费的通知点击，不影响已注册的监听器。
    public func clearPendingTaps() {
        events.clear()
    }

    /// 封装当前实例使用的系统调用，测试时可替换为内存实现。
    private let system: NotificationSystem

    /// 创建独立实例，不发起授权或注册。应用需保留实例并向同一实例转发事件。
    public convenience init() {
        self.init(system: .live)
    }

    /// 使用指定的系统适配器创建实例。
    /// - Parameter system: 负责授权、状态查询、注册与角标的操作集合。
    init(system: NotificationSystem) {
        self.system = system
    }

    /// 查询最新授权状态，适合从系统设置返回后刷新 SwiftUI 页面。
    /// - Returns: 系统原始状态，包括尚未询问、拒绝、允许及临时授权等情况。
    public func authorizationStatus() async -> UNAuthorizationStatus {
        await system.status()
    }

    /// 申请通知权限，不自动注册远程通知。
    /// - Parameter options: 请求的权限集合，默认包含提醒、声音与角标。
    /// - Returns: 系统返回的授权结果。用户拒绝时返回 false。
    /// - Throws: 系统无法完成授权请求时返回的错误。
    public func requestAuthorization(
        options: UNAuthorizationOptions = [.alert, .sound, .badge]
    ) async throws -> Bool {
        try await system.authorize(options)
    }

    /// 发起远程通知注册。应用应通过代理将异步结果转给注册成功或失败方法。
    public func registerForRemoteNotifications() {
        system.register()
    }

    /// 处理首次注册及后续令牌更新，先保存再通知观察者，不假设令牌长度。
    /// - Parameter deviceToken: 系统注册成功回调提供的原始字节。
    public func didRegister(deviceToken: Data) {
        self.deviceToken = deviceToken
        onDeviceToken?(deviceToken)
    }

    /// 将注册失败原样交给应用，不自动重试。
    /// - Parameter error: 系统注册失败回调提供的错误。
    public func didFailToRegister(error: any Error) {
        onRegistrationFailure?(error)
    }

    /// 转发前台或后台收到的远程通知，不产生点击事件。
    /// - Parameter userInfo: 包含 aps 及业务自定义字段的原始字典。
    public func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) {
        events.receive(PushNotification(userInfo: userInfo))
        onReceive?(userInfo)
    }

    /// 转发通知点击、操作按钮或文本回复，不重复触发接收事件。
    /// - Parameters:
    ///   - userInfo: 通知内容中的原始字典。
    ///   - actionIdentifier: 系统返回的操作标识，默认为点击通知主体。
    ///   - userText: 文本操作的回复内容，其他操作默认传 nil。
    ///   - responseID: 同次点击的稳定标识，用于 SwiftUI 队列去重，默认不去重。
    public func didReceiveResponse(
        _ userInfo: [AnyHashable: Any],
        actionIdentifier: String = UNNotificationDefaultActionIdentifier,
        userText: String? = nil,
        responseID: String? = nil
    ) {
        if actionIdentifier == UNNotificationDefaultActionIdentifier {
            events.enqueue(PushNotification(userInfo: userInfo), id: responseID)
        }
        onResponse?(userInfo, actionIdentifier, userText)
    }

    /// 更新应用图标上的角标，不修改通知中心里的消息。
    /// - Parameter count: 目标数量，零或负数均清除角标。
    /// - Throws: 支持异步设置角标的系统返回的错误。
    public func setBadgeCount(_ count: Int) async throws {
        try await system.badge(max(0, count))
    }

    /// 清除应用图标角标。
    /// - Throws: 系统无法设置角标时返回的错误。
    public func clearBadge() async throws {
        try await setBadgeCount(0)
    }
}
