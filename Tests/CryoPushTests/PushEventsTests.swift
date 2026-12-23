import Foundation
import Testing
import UserNotifications
@testable import CryoPush

/// 独立模拟 SwiftUI 页面挂载与应用代理事件，不依赖真实设备授权。
@MainActor
struct PushEventsTests {
    /// 模拟冷启动、恢复登录、切换模块、目标页出现及重复注册。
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

    /// 两个匹配者只交付一次，先出现的页面消失后由另一个页面消费。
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

    /// 未知类型不阻塞其他点击，切换账号后清除残留事件。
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

    /// 接收事件可多播，离开后不补发，自定义操作与关闭通知不会触发默认跳转。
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

    /// 验证真实异步调度及路由回调内暂停后的恢复，不手动触发队列。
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
