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

/// 在主执行器上串行分发通知。每个管理器独立持有队列。 Serialize delivery on the main actor with one queue per manager.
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
        /// 系统响应标识，等待页面期间保持去重。 Keep this ID protected while awaiting a page.
        let responseID: String?

        /// 保存载荷和可选去重标识。 Store the payload and optional deduplication key.
        init(_ notification: PushNotification, id: String?) {
            self.notification = notification
            self.responseID = id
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
    /// 按到达顺序保留未消费的点击。 Pending taps in arrival order.
    private var pending: [Pending] = []
    /// 最近已接收的系统响应标识，避免同一响应重复进入队列。 Recent response identifiers used to suppress retries.
    private var recent: [String] = []
    /// 等待根视图完成初始化。 Wait for root initialization.
    private var ready = false
    /// 合并同一轮 SwiftUI 挂载过程中产生的多次检查。 Coalesce checks during a SwiftUI update.
    private var scheduled = false
    /// 回调重入时由当前循环继续处理。 Prevent nested drains from consuming the same tap.
    private var draining = false

    /// 切换根视图的交付开关，暂停时仍保存点击。 Pause or resume delivery without discarding pending taps.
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

    /// 保存点击，最多保留最近 64 条，避免无匹配页面时无限增长。 Retain at most the last 64 pending taps.
    /// - Parameters:
    ///   - notification: 点击对应的载荷。 Payload associated with the tap.
    ///   - id: 同一系统响应的稳定标识。缺省时每次转发均视作新点击。 Response identity. Nil treats each call as a new tap.
    func enqueue(_ notification: PushNotification, id: String?) {
        if let id {
            guard !recent.contains(id), !pending.contains(where: { $0.responseID == id }) else { return }
            recent.append(id)
            if recent.count > 64 { recent.removeFirst() }
        }
        pending.append(Pending(notification, id: id))
        if pending.count > 64 { pending.removeFirst() }
        schedule()
    }

    /// 清除尚未处理的点击，供注销或切换账号时使用。 Discard pending taps on account changes.
    func clear() { pending.removeAll() }

    /// 等本轮视图挂载结束后再检查，避免子页面早于根视图拿到冷启动事件。 Defer until the current view mounting pass completes.
    private func schedule() {
        guard ready, !scheduled, !pending.isEmpty else { return }
        scheduled = true
        Task { @MainActor in
            scheduled = false
            drain()
        }
    }

    /// 先分发再消费。未匹配的事件继续等待，不阻塞后续其他类型的点击。 Route before consumption. Unmatched taps do not block other modules.
    func drain() {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        /// 每轮只处理开始时的事件，回调新入队的点击留给下一轮。 Defer reentrant arrivals to the next turn.
        var index = 0
        for _ in 0..<pending.count {
            guard ready, index < pending.count else { break }
            let item = pending[index]
            /// 清空或溢出会移动队首，下一轮从头检查。 Restart next turn if clearing or eviction shifted the queue.
            func isCurrent() -> Bool {
                ready && index < pending.count && pending[index] === item
            }
            if !item.routed {
                for id in order {
                    guard case .route(let route) = listeners[id] else { continue }
                    item.routed = true
                    route(item.notification)
                    break
                }
            }
            guard isCurrent() else { return }
            var consumed = false
            for id in order {
                guard case let .tap(matches, action) = listeners[id] else { continue }
                let matched = matches(item.notification)
                /// 回调可能暂停交付或清空队列。 Revalidate after callbacks before removing this exact tap.
                guard isCurrent() else { return }
                guard matched, listeners[id] != nil else { continue }
                pending.remove(at: index)
                consumed = true
                action(item.notification)
                break
            }
            if !consumed { index += 1 }
        }
    }
}
