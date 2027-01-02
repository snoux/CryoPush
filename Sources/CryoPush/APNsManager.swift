import Foundation
import UserNotifications

/// 在主执行器上管理 APNs 注册、通知权限、消息转发与应用角标。 Manages APNs registration, permissions, events and badges on the main actor.
///
/// 由应用持有实例并转发系统回调。管理器不安装代理、不持久化令牌，也不执行网络请求。 Forward system callbacks to a retained instance. It installs no delegate, stores no token on disk and performs no uploads.
@MainActor
public final class APNsManager {
    /// 供应用入口与多个 SwiftUI 场景共用的进程内实例。 Process-wide instance used by SwiftUI modifiers and the optional delegate.
    public static let shared = APNsManager()

    /// 最近一次注册成功的原始令牌。首次成功之前为 nil，注册失败不会覆盖上次成功值。 Last successful token, initially nil. Failure leaves the previous value intact.
    public private(set) var deviceToken: Data?

    /// 当前令牌的小写十六进制表示，每字节两位，保留前导零。未注册成功时为 nil。 Lowercase hex with two digits per byte, or nil before the first success.
    public var deviceTokenString: String? {
        deviceToken?.map { String(format: "%02x", $0) }.joined()
    }

    /// 每次注册成功时同步调用，传入最新的原始令牌，包含相同值的重复回调。 Runs synchronously on every successful callback, even for unchanged bytes.
    public var onDeviceToken: (@MainActor (Data) -> Void)?

    /// 注册失败时同步传入系统错误，重试时机由应用决定。 Receives the registration error synchronously. The app decides when to retry.
    public var onRegistrationFailure: (@MainActor (any Error) -> Void)?

    /// 收到远程通知时同步传入完整载荷，前台展示与后台任务完成状态由应用决定。 Receives the complete payload synchronously. The host controls presentation and background completion.
    public var onReceive: (@MainActor ([AnyHashable: Any]) -> Void)?

    /// 用户响应通知时依次传入完整载荷、系统或自定义操作标识、可选的文本回复。 Receives the payload, action identifier and optional reply for every response, including duplicates.
    public var onResponse: (@MainActor ([AnyHashable: Any], String, String?) -> Void)?

    /// SwiftUI 事件分发，与传统单回调并行工作。 Feeds SwiftUI independently of the raw callbacks.
    let events = PushEvents()

    /// 注销或切换账号时移除未消费的通知点击，不影响已注册的监听器和去重记录。 Discard the pending tap on logout without removing listeners or recent deduplication IDs.
    public func clearPendingTaps() {
        events.clear()
    }

    /// 封装当前实例使用的系统调用，测试时可替换为内存实现。 Replaceable platform calls for isolated tests.
    private let system: NotificationSystem

    /// 创建独立实例，不发起授权或注册。应用需保留实例并向同一实例转发事件。 Create a separate manager without registration or permission prompts. Retain it for subsequent callbacks.
    public convenience init() {
        self.init(system: .live)
    }

    /// 使用指定的系统适配器创建实例。 Create a manager with injected platform operations.
    /// - Parameter system: 负责授权、状态查询、注册与角标的操作集合。 Permission, settings, registration and badge operations.
    init(system: NotificationSystem) {
        self.system = system
    }

    /// 查询最新授权状态，适合从系统设置返回后刷新 SwiftUI 页面。 Refresh permission status after returning from Settings.
    /// - Returns: 系统原始状态，包括尚未询问、拒绝、允许及临时授权等情况。 The native status, including provisional and undetermined states.
    public func authorizationStatus() async -> UNAuthorizationStatus {
        await system.status()
    }

    /// 申请通知权限，不自动注册远程通知。 Ask for permission independently of APNs registration.
    /// - Parameter options: 请求的权限集合，默认包含提醒、声音与角标。 Requested permissions, defaulting to alerts, sounds and badges.
    /// - Returns: 系统返回的授权结果。用户拒绝时返回 false。 The system decision, false for denial.
    /// - Throws: 系统无法完成授权请求时返回的错误。 The system error if the request cannot complete.
    public func requestAuthorization(
        options: UNAuthorizationOptions = [.alert, .sound, .badge]
    ) async throws -> Bool {
        try await system.authorize(options)
    }

    /// 发起远程通知注册。应用应通过代理将异步结果转给注册成功或失败方法。 Start registration. Forward the asynchronous success or failure through your app delegate.
    public func registerForRemoteNotifications() {
        system.register()
    }

    /// 处理首次注册及后续令牌更新，先保存再通知观察者，不假设令牌长度。 Store the variable-length token before notifying observers, including on rotation.
    /// - Parameter deviceToken: 系统注册成功回调提供的原始字节。 Raw bytes from the registration callback.
    public func didRegister(deviceToken: Data) {
        self.deviceToken = deviceToken
        onDeviceToken?(deviceToken)
    }

    /// 将注册失败原样交给应用，不自动重试。 Forward registration failure without automatic retries.
    /// - Parameter error: 系统注册失败回调提供的错误。 Original system registration error.
    public func didFailToRegister(error: any Error) {
        onRegistrationFailure?(error)
    }

    /// 转发前台或后台收到的远程通知，不产生点击事件。 Broadcast foreground or background delivery without synthesizing a tap.
    /// - Parameter userInfo: 包含 aps 及业务自定义字段的原始字典。 Original dictionary including aps and application fields.
    public func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) {
        events.receive(PushNotification(userInfo: userInfo))
        onReceive?(userInfo)
    }

    /// 原始回调接收每次响应。仅主体点击参与 SwiftUI 分发，等待期间只保留最新一次。
    /// 已就绪时可在原始回调后立即交付。 Raw callbacks receive every response. Only body taps reach SwiftUI.
    /// A ready listener can receive the tap immediately after the raw callback. Only the newest pending tap is retained.
    /// - Parameters:
    ///   - userInfo: 通知内容中的原始字典。 Original notification content dictionary.
    ///   - actionIdentifier: 系统返回的操作标识，默认为点击通知主体。 System action identifier, defaulting to a tap on the notification body.
    ///   - userText: 文本操作的回复内容，其他操作默认传 nil。 Text reply, nil for other actions.
    ///   - responseID: 同次点击的稳定标识，用于 SwiftUI 点击去重，默认不去重。 Stable ID shared by duplicate paths. Nil disables SwiftUI deduplication.
    public func didReceiveResponse(
        _ userInfo: [AnyHashable: Any],
        actionIdentifier: String = UNNotificationDefaultActionIdentifier,
        userText: String? = nil,
        responseID: String? = nil
    ) {
        func forwardRaw() { onResponse?(userInfo, actionIdentifier, userText) }
        guard actionIdentifier == UNNotificationDefaultActionIdentifier else {
            forwardRaw()
            return
        }
        events.receiveTap(PushNotification(userInfo: userInfo), id: responseID, forwardRaw: forwardRaw)
    }

    /// 更新应用图标上的角标，不修改通知中心里的消息。 Set the app icon badge independently of notification removal.
    /// - Parameter count: 目标数量，零或负数均清除角标。 Zero and negative values clear the badge.
    /// - Throws: 支持异步设置角标的系统返回的错误。 System write errors on platforms with asynchronous badge support.
    public func setBadgeCount(_ count: Int) async throws {
        try await system.badge(max(0, count))
    }

    /// 清除应用图标角标。 Remove the app icon badge.
    /// - Throws: 系统无法设置角标时返回的错误。 System errors reported when setting the count to zero.
    public func clearBadge() async throws {
        try await setBadgeCount(0)
    }
}
