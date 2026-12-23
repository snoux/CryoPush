import Foundation

/// 一次远程通知的载荷。点击与前台接收独立交付，业务字段由应用解释。
public struct PushNotification {
    /// 原始 APNs 字典，包括 aps 与自定义字段。
    public let userInfo: [AnyHashable: Any]

    /// 顶层 type 字符串。使用其他协议时可通过自定义条件匹配。
    public var type: String? { userInfo["type"] as? String }

    /// 从应用转发的载荷创建通知。
    /// - Parameter userInfo: 未裁剪的通知字典。
    public init(userInfo: [AnyHashable: Any]) {
        self.userInfo = userInfo
    }
}

/// 在主执行器上串行分发通知。每个管理器独立持有队列。
@MainActor
final class PushEvents {
    /// 可见视图提供的回调。
    enum Listener {
        /// 将每次接收广播给所有可见订阅者。
        case receive(@MainActor (PushNotification) -> Void)
        /// 选择业务模块，不消费点击。
        case route(@MainActor (PushNotification) -> Void)
        /// 先匹配再消费，仅调用首个匹配的处理器。
        case tap(@MainActor (PushNotification) -> Bool, @MainActor (PushNotification) -> Void)
    }

    /// 点击及其分发状态，页面重现时不再次切换模块。
    private struct Pending {
        /// 业务页面需要处理的载荷。
        let notification: PushNotification
        /// 是否已执行全局模块选择。
        var routed = false
    }

    /// 按出现顺序保存监听器，标识用于精确注销。
    private var listeners: [(id: UUID, listener: Listener)] = []
    /// 按到达顺序保留未消费的点击。
    private var pending: [Pending] = []
    /// 最近已接收的系统响应标识，避免同一响应重复进入队列。
    private var recent: [String] = []
    /// 等待根视图完成初始化。
    private var ready = false
    /// 合并同一轮 SwiftUI 挂载过程中产生的多次检查。
    private var scheduled = false
    /// 回调重入时由当前循环继续处理。
    private var draining = false

    /// 切换根视图的交付开关，暂停时仍保存点击。
    /// - Parameter value: 为 true 时允许分发和消费。
    func setReady(_ value: Bool) {
        ready = value
        if value { schedule() }
    }

    /// 添加或替换同一视图的订阅。
    /// - Parameters:
    ///   - id: 视图生命周期内稳定的标识。
    ///   - listener: 当前可见视图的处理逻辑。
    func listen(_ id: UUID, _ listener: Listener) {
        remove(id)
        listeners.append((id, listener))
        schedule()
    }

    /// 移除指定视图的订阅并释放回调。
    /// - Parameter id: 注册时使用的标识。
    func remove(_ id: UUID) {
        listeners.removeAll { $0.id == id }
    }

    /// 广播给当前订阅者，不向之后出现的页面补发。
    /// - Parameter notification: 新收到的远程通知。
    func receive(_ notification: PushNotification) {
        for case (_, .receive(let action)) in listeners { action(notification) }
    }

    /// 保存点击，最多保留最近 64 条，避免无匹配页面时无限增长。
    /// - Parameters:
    ///   - notification: 点击对应的载荷。
    ///   - id: 同一系统响应的稳定标识。缺省时每次转发均视作新点击。
    func enqueue(_ notification: PushNotification, id: String?) {
        if let id {
            guard !recent.contains(id) else { return }
            recent.append(id)
            if recent.count > 64 { recent.removeFirst() }
        }
        pending.append(Pending(notification: notification))
        if pending.count > 64 { pending.removeFirst() }
        schedule()
    }

    /// 清除尚未处理的点击，供注销或切换账号时使用。
    func clear() { pending.removeAll() }

    /// 等本轮视图挂载结束后再检查，避免子页面早于根视图拿到冷启动事件。
    private func schedule() {
        guard ready, !scheduled, !pending.isEmpty else { return }
        scheduled = true
        Task { @MainActor in
            scheduled = false
            drain()
        }
    }

    /// 先分发再消费。未匹配的事件继续等待，不阻塞后续其他类型的点击。
    func drain() {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        var index = 0
        while ready, index < pending.count {
            let notification = pending[index].notification
            if !pending[index].routed,
               case .route(let route) = listeners.first(where: {
                   if case .route = $0.listener { return true }
                   return false
               })?.listener {
                pending[index].routed = true
                route(notification)
                continue
            }
            let consumer = listeners.first { entry in
                guard case let .tap(matches, _) = entry.listener else { return false }
                return matches(notification)
            }
            if case .tap(_, let action) = consumer?.listener {
                /// 在业务回调之前移除，避免导航引发视图重建时重复消费。
                pending.remove(at: index)
                action(notification)
            } else {
                index += 1
            }
        }
    }
}
