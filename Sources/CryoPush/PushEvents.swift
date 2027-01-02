import Foundation

/// 一次远程通知的载荷。点击与前台接收独立交付，业务字段由应用解释。 A remote payload. Receipt and interaction are separate events. The app interprets custom fields.
public struct PushNotification {
    /// 原始 APNs 字典，包括 aps 与自定义字段。 Original APNs dictionary including aps and custom keys.
    public let userInfo: [AnyHashable: Any]

    /// 顶层 type 字符串。使用其他协议时可通过自定义条件匹配。 Top-level type string, or nil for other schemas. Use a predicate for custom routing.
    public var type: String? { userInfo["type"] as? String }

    /// 从应用转发的载荷创建通知。 Wrap a forwarded payload.
    /// - Parameter userInfo: 未裁剪的通知字典。 Complete notification dictionary.
    public init(userInfo: [AnyHashable: Any]) {
        self.userInfo = userInfo
    }
}

/// 在主执行器上串行分发通知。每个管理器只暂存最后一次点击。 Each manager keeps only the latest pending tap on the main actor.
@MainActor
final class PushEvents {
    /// 可见视图提供的回调。 Callbacks installed by visible views.
    enum Listener {
        /// 将每次接收广播给所有可见订阅者。 Broadcast to active subscribers.
        case receive(@MainActor (PushNotification) -> Void)
        /// 选择业务模块，不消费点击。 Select a module without consuming the tap.
        case route(@MainActor (PushNotification) -> Void)
        /// 先匹配再消费，仅调用首个匹配的处理器。 Invoke only the first matching handler.
        case tap(@MainActor (PushNotification) -> Bool, @MainActor (PushNotification) -> Void)
    }

    /// 点击及其分发状态，页面重现时不再次切换模块。 Keep routing state across page appearances.
    private final class Pending {
        /// 每次新点击都有独立的路由状态。 Each tap starts with its own routing state.
        init(_ notification: PushNotification) {
            self.notification = notification
        }

        /// 业务页面需要处理的载荷。 Payload awaiting a consumer.
        let notification: PushNotification
        /// 是否已执行全局模块选择。 Whether module selection has already run.
        var routed = false
    }

    /// 按出现顺序保存监听器，标识用于精确注销。 Keep appearance order and support targeted cancellation.
    private var listeners: [UUID: Listener] = [:]
    /// 首次注册顺序，替换闭包不改变优先级。 Replacement preserves first-registration priority.
    private var order: [UUID] = []
    /// 尚未消费的最新点击。 Only the most recent unconsumed tap.
    private var pending: Pending?
    /// 仅记录最近 64 个标识，防止重复转发覆盖新点击。 Keep IDs only so a replay cannot replace a newer tap.
    private var recent: [String] = []
    /// 等待根视图完成初始化。 Wait for root initialization.
    private var ready = false
    /// 合并同一轮 SwiftUI 挂载过程中产生的多次检查。 Coalesce checks during a SwiftUI update.
    private var scheduled = false
    /// 回调中收到的新点击延后处理，避免递归交付。 Defer reentrant taps to avoid recursive delivery.
    private var delivering = false

    /// 切换根视图的交付开关，暂停时仍保存点击。 Pause or resume delivery without discarding the latest tap.
    /// - Parameter value: 为 true 时允许分发和消费。 True enables routing and consumption.
    func setReady(_ value: Bool) {
        ready = value
        if value { schedule() }
    }

    /// 添加或替换同一视图的订阅。 Add or replace a view subscription.
    /// - Parameters:
    ///   - id: 视图生命周期内稳定的标识。 Stable view identity.
    ///   - listener: 当前可见视图的处理逻辑。 Callback for the current view.
    func listen(_ id: UUID, _ listener: Listener) {
        if listeners.updateValue(listener, forKey: id) == nil { order.append(id) }
        schedule()
    }

    /// 移除指定视图的订阅并释放回调。 Release a subscription.
    /// - Parameter id: 注册时使用的标识。 Registration identity.
    func remove(_ id: UUID) {
        listeners[id] = nil
        order.removeAll { $0 == id }
    }

    /// 广播给当前订阅者，不向之后出现的页面补发。 Broadcast only to current subscribers without replay.
    /// - Parameter notification: 新收到的远程通知。 New remote payload.
    func receive(_ notification: PushNotification) {
        for id in order {
            if case .receive(let action) = listeners[id] { action(notification) }
        }
    }

    /// 只替换未交付的点击。原始回调始终先执行，可清除暂存或暂停分发。
    /// Replace only a pending tap. The raw callback runs before delivery and may clear or pause it.
    /// - Parameters:
    ///   - notification: 点击对应的载荷。 Payload associated with the tap.
    ///   - id: 同次响应的稳定标识，nil 不去重。 Stable response ID, or nil to disable deduplication.
    ///   - forwardRaw: 每次转发均调用，包括重复响应。 Called even for duplicate responses.
    func receiveTap(_ notification: PushNotification, id: String?, forwardRaw: () -> Void = {}) {
        if let id {
            guard !recent.contains(id) else {
                forwardRaw()
                return
            }
            recent.append(id)
            if recent.count > 64 { recent.removeFirst() }
        }
        let item = Pending(notification)
        pending = item
        forwardRaw()
        guard pending === item else { return }
        if delivering {
            schedule()
        } else {
            deliverPending()
        }
    }

    /// 清除未消费的点击，保留去重记录。 Discard the pending tap without forgetting recent IDs.
    func clear() { pending = nil }

    /// 等本轮视图挂载结束后再检查，避免子页面早于根视图拿到冷启动事件。 Defer until the current view mounting pass completes.
    private func schedule() {
        guard ready, !scheduled, pending != nil else { return }
        scheduled = true
        Task { @MainActor in
            scheduled = false
            deliverPending()
        }
    }

    /// 先路由再匹配。回调可能清除或替换点击，交付前必须重新检查。
    /// Route before matching. Callbacks may clear or replace the tap, so check its identity before delivery.
    func deliverPending() {
        guard ready, !delivering, let item = pending else { return }
        delivering = true
        defer { delivering = false }

        if !item.routed {
            for id in order {
                guard case .route(let route) = listeners[id] else { continue }
                item.routed = true
                route(item.notification)
                break
            }
        }
        guard ready, pending === item else { return }
        for id in order {
            guard case let .tap(matches, action) = listeners[id] else { continue }
            let matched = matches(item.notification)
            guard ready, pending === item else { return }
            guard matched, listeners[id] != nil else { continue }
            pending = nil
            action(item.notification)
            return
        }
    }
}
