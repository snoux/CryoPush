import SwiftUI

/// 从根视图外层向内传递应用就绪状态。 Propagate readiness from outside the root modifier.
private struct PushReadiness: EnvironmentKey {
    /// 未设置时，根视图显示即允许处理点击。 Allow taps on appearance unless explicitly gated.
    static let defaultValue = true
}

/// 将根视图生命周期和环境中的就绪状态同步到共享管理器。 Synchronize root visibility and readiness with the shared queue.
@MainActor
private struct PushRoot: ViewModifier {
    /// 由外层 pushReady 修饰符提供的状态。 Read the outer pushReady value.
    @Environment(\.pushDeliveryReady) private var ready

    /// 在出现、状态变化和消失时同步开关。 Track appearance, readiness changes and disappearance.
    /// - Parameter content: 业务根视图。 The application root.
    /// - Returns: 绑定交付状态的视图。 Root bound to the delivery gate.
    func body(content: Content) -> some View {
        content.onAppear { APNsManager.shared.events.setReady(ready) }
            .onChange(of: ready) { APNsManager.shared.events.setReady($0) }
            .onDisappear { APNsManager.shared.events.setReady(false) }
    }
}

/// 将一次监听限定在视图出现至消失期间。 Limit a subscription to the appearance interval.
@MainActor
private struct PushSubscription: ViewModifier {
    /// SwiftUI 重新计算 body 时沿用同一订阅标识。 Preserve identity across body updates.
    @State private var id = UUID()
    /// 视图出现时注册的事件处理器。 Handler installed on appearance.
    let listener: PushEvents.Listener

    /// 绑定和移除当前订阅。 Install and remove this subscription.
    /// - Parameter content: 接收事件的页面。 The subscribing page.
    /// - Returns: 生命周期受 SwiftUI 管理的页面。 Page with lifecycle-bound delivery.
    func body(content: Content) -> some View {
        content.onAppear { APNsManager.shared.events.listen(id, listener) }
            .onDisappear { APNsManager.shared.events.remove(id) }
    }
}

@MainActor
public extension View {
    /// 在一个应用根视图上启动点击交付，不申请权限或替换代理。 Enable tap delivery on one app root without prompting or replacing delegates.
    /// - Returns: 接入共享管理器的根视图。 Root connected to the shared manager.
    func cryoPush() -> some View {
        modifier(PushRoot())
    }

    /// 控制点击交付。请写在 cryoPush() 之后，暂停期间仍可接收实时消息。 Place after cryoPush() to pause taps while keeping live receipts enabled.
    /// - Parameter ready: 用户状态与导航容器准备完成时传 true，默认 true。 Pass true once session and navigation are ready. Defaults to true.
    /// - Returns: 携带就绪状态的根视图。 Root carrying the delivery gate.
    func pushReady(_ ready: Bool) -> some View {
        environment(\.pushDeliveryReady, ready)
    }

    /// 注册唯一的全局分发入口，用于切换 Tab，不消费点击。 Register one global module selector. Routing does not consume the tap.
    /// - Parameter action: 收到点击时执行的模块选择逻辑。 Select a tab or module before page delivery.
    /// - Returns: 绑定全局路由的视图。 View hosting the router.
    func onPushRoute(_ action: @escaping @MainActor (PushNotification) -> Void) -> some View {
        modifier(PushSubscription(listener: .route(action)))
    }

    /// 按顶层 type 字段消费通知点击。 Consume taps matching the top-level type string.
    /// - Parameters:
    ///   - type: 需要精确匹配的字符串。 Exact case-sensitive value.
    ///   - action: 首个匹配的可见订阅者执行的处理逻辑。 Handler for the first matching visible subscriber.
    /// - Returns: 监听指定类型点击的页面。 Page listening for the specified type.
    func onPushTap(type: String, _ action: @escaping @MainActor (PushNotification) -> Void) -> some View {
        onPushTap(where: { $0.type == type }, action)
    }

    /// 消费符合条件的点击，未匹配时暂存至页面出现。建议绑定到模块导航容器。 Consume matching taps on a navigation container. Unmatched taps remain queued until a consumer appears.
    /// - Parameters:
    ///   - matches: 无副作用的匹配条件，默认接受所有点击。 Side-effect-free predicate accepting all taps by default.
    ///   - action: 点击出队后执行一次的业务操作。 Runs once after the tap leaves the queue.
    /// - Returns: 参与点击匹配的视图。 View eligible for tap delivery.
    func onPushTap(
        where matches: @escaping @MainActor (PushNotification) -> Bool = { _ in true },
        _ action: @escaping @MainActor (PushNotification) -> Void
    ) -> some View {
        modifier(PushSubscription(listener: .tap(matches, action)))
    }

    /// 订阅可见期间的实时通知，同一条通知可交给多个页面。 Observe live notifications while visible. Multiple pages can receive the same event.
    /// - Parameters:
    ///   - matches: 自定义过滤条件，默认接受全部通知。 Optional filter accepting all receipts by default.
    ///   - action: 条件满足时执行的刷新操作。 Refresh the page on a matching receipt.
    /// - Returns: 监听通知接收事件的页面。 View observing live deliveries.
    func onPushReceive(
        where matches: @escaping @MainActor (PushNotification) -> Bool = { _ in true },
        _ action: @escaping @MainActor (PushNotification) -> Void
    ) -> some View {
        modifier(PushSubscription(listener: .receive { if matches($0) { action($0) } }))
    }
}

private extension EnvironmentValues {
    /// 根视图读取的点击交付开关。 Delivery gate read by the root modifier.
    var pushDeliveryReady: Bool {
        get { self[PushReadiness.self] }
        set { self[PushReadiness.self] = newValue }
    }
}
