import Foundation
import Testing
import UserNotifications
@testable import CryoPush

/// 独立模拟 SwiftUI 页面挂载与应用代理事件，不依赖真实设备授权。 Simulate views and delegates without permissions.
@MainActor
struct PushEventsTests {
    /// 模拟冷启动、恢复登录、切换模块、目标页出现及重复注册。 Exercise delayed cold-start navigation and replay protection.
    @Test func coldStart() {
        let manager = APNsManager()
        let events = manager.events
        var trace: [String] = []
        manager.didReceiveResponse(["type": "order", "id": "42"], responseID: "a")
        events.listen(UUID(), .route { trace.append($0.type ?? "") })
        events.drain()
        #expect(trace.isEmpty)
        events.setReady(true)
        events.drain()
        #expect(trace == ["order"])
        let page = UUID()
        events.listen(page, .tap({ $0.type == "order" }, { trace.append($0.userInfo["id"] as? String ?? "") }))
        events.drain()
        events.remove(page)
        events.listen(page, .tap({ _ in true }, { _ in trace.append("duplicate") }))
        manager.didReceiveResponse(["type": "order"], responseID: "a")
        events.drain()
        #expect(trace == ["order", "42"])
    }

    /// 两个匹配者只交付一次，先出现的页面消失后由另一个页面消费。 Only the first active match consumes each tap.
    @Test func firstMatchAndRemoval() {
        let manager = APNsManager()
        let events = manager.events
        var trace: [Int] = []
        let first = UUID()
        events.setReady(true)
        events.listen(first, .tap({ _ in true }, { _ in trace.append(1) }))
        events.listen(UUID(), .tap({ _ in true }, { _ in trace.append(2) }))
        events.listen(UUID(), .route { _ in trace.append(0) })
        manager.didReceiveResponse([:])
        events.drain()
        events.remove(first)
        manager.didReceiveResponse([:])
        events.drain()
        #expect(trace == [0, 1, 0, 2])
    }

    /// 未知类型不阻塞其他点击，切换账号后清除残留事件。 Verify independent routing and logout cleanup.
    @Test func filteringAndLogout() {
        let manager = APNsManager()
        let events = manager.events
        var ids: [Int] = []
        events.setReady(true)
        events.listen(UUID(), .tap({ $0.userInfo["kind"] as? Int == 3 }, {
            ids.append($0.userInfo["id"] as? Int ?? -1)
        }))
        manager.didReceiveResponse(["kind": 1])
        for id in 1...2 { manager.didReceiveResponse(["kind": 3, "id": id]) }
        events.drain()
        manager.clearPendingTaps()
        events.listen(UUID(), .tap({ _ in true }, { _ in ids.append(-1) }))
        events.drain()
        #expect(ids == [1, 2])
    }

    /// 接收事件可多播，离开后不补发，自定义操作与关闭通知不会触发默认跳转。 Broadcast receipts and exclude nondefault actions.
    @Test func broadcastsAndActions() {
        let manager = APNsManager()
        let events = manager.events
        var trace: [String] = []
        let page = UUID()
        events.listen(page, .receive { _ in trace.append("a") })
        events.listen(UUID(), .receive { _ in trace.append("b") })
        manager.didReceiveRemoteNotification([:])
        events.remove(page)
        manager.didReceiveRemoteNotification([:])
        events.setReady(true)
        events.listen(UUID(), .tap({ _ in true }, { _ in trace.append("tap") }))
        manager.onResponse = { _, _, _ in trace.append("raw") }
        manager.didReceiveResponse([:], actionIdentifier: "reply")
        manager.didReceiveResponse([:], actionIdentifier: UNNotificationDismissActionIdentifier)
        events.drain()
        #expect(trace == ["a", "b", "b", "raw", "raw"])
    }

    /// 验证真实异步调度及路由回调内暂停后的恢复，不手动触发队列。 Pause and resume delivery during asynchronous routing.
    @Test func asynchronousDelivery() async {
        let manager = APNsManager()
        let events = manager.events
        var trace: [String] = []
        events.listen(UUID(), .route { [weak events] _ in
            trace.append("route")
            events?.setReady(false)
        })
        events.listen(UUID(), .tap({ _ in true }, { _ in trace.append("tap") }))
        manager.didReceiveResponse([:])
        events.setReady(true)
        for _ in 0..<100 where trace.isEmpty { await Task.yield() }
        #expect(trace == ["route"])
        events.setReady(true)
        for _ in 0..<100 where trace.count < 2 { await Task.yield() }
        #expect(trace == ["route", "tap"])
    }
}

extension PushEventsTests {
    /// 替换同一订阅不能改变优先级。 Updating a subscription preserves its priority.
    @Test func stablePriority() {
        let events = PushEvents()
        let first = UUID()
        var result = 0
        events.listen(first, .tap({ _ in true }, { _ in result = 1 }))
        events.listen(UUID(), .tap({ _ in true }, { _ in result = 2 }))
        events.listen(first, .tap({ _ in true }, { _ in result = 3 }))
        events.setReady(true)
        events.enqueue(.init(userInfo: [:]), id: nil)
        events.drain()
        #expect(result == 3)
    }

    /// 等待页面期间仍需去重。 Keep pending IDs protected beyond the recent history.
    @Test func pendingIDSurvivesHistoryRotation() {
        let events = PushEvents()
        events.setReady(true)
        events.listen(UUID(), .tap({ $0.type == "other" }, { _ in }))
        let order = PushNotification(userInfo: ["type": "order"])
        events.enqueue(order, id: "cold")
        for i in 0..<64 {
            events.enqueue(.init(userInfo: ["type": "other"]), id: String(i))
            events.drain()
        }
        events.enqueue(order, id: "cold")
        var count = 0
        events.listen(UUID(), .tap({ _ in true }, { _ in count += 1 }))
        events.drain()
        #expect(count == 1)
    }

    /// 回调内退出账号后不能交付旧事件。 Replacing the queue must invalidate the current match.
    @Test func replaceDuringMatch() {
        let events = PushEvents()
        var result: [String] = []
        events.setReady(true)
        events.listen(UUID(), .tap({ [weak events] note in
            if note.type == "old" {
                events?.clear()
                events?.enqueue(.init(userInfo: ["type": "new"]), id: nil)
            }
            return true
        }, { result.append($0.type ?? "") }))
        events.enqueue(.init(userInfo: ["type": "old"]), id: nil)
        events.drain()
        events.drain()
        #expect(result == ["new"])
    }

    /// 广播期间注销立即生效。 Cancellation during a broadcast takes effect immediately.
    @Test func removeDuringBroadcast() {
        let events = PushEvents()
        var count = 0
        let second = UUID()
        events.listen(UUID(), .receive { [weak events] _ in events?.remove(second) })
        events.listen(second, .receive { _ in count += 1 })
        events.receive(.init(userInfo: [:]))
        #expect(count == 0)
    }
}

extension PushEventsTests {
    /// 多任务同时转发同一响应只消费一次。 Concurrent forwards share a single SwiftUI delivery.
    @Test func concurrentResponses() async {
        let manager = APNsManager()
        var raw = 0
        var taps = 0
        manager.onResponse = { _, _, _ in raw += 1 }
        manager.events.listen(UUID(), .tap({ _ in true }, { _ in taps += 1 }))
        manager.events.setReady(true)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<100 {
                group.addTask { await manager.didReceiveResponse([:], responseID: "same") }
            }
        }
        manager.events.drain()
        #expect(raw == 100)
        #expect(taps == 1)
    }

    /// 溢出后保留最近 64 条并按到达顺序消费。 Deliver the newest 64 taps in order after overflow.
    @Test func overflowAndResume() {
        let events = PushEvents()
        var result: [Int] = []
        events.listen(UUID(), .tap({ _ in true }, { result.append($0.userInfo["id"] as? Int ?? -1) }))
        for id in 0..<80 { events.enqueue(.init(userInfo: ["id": id]), id: nil) }
        events.setReady(true)
        events.drain()
        #expect(result == Array(16..<80))
    }
}
