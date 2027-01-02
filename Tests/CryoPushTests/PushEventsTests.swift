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
        events.deliverPending()
        #expect(trace.isEmpty)
        events.setReady(true)
        events.deliverPending()
        #expect(trace == ["order"])
        let page = UUID()
        events.listen(page, .tap({ $0.type == "order" }, { trace.append($0.userInfo["id"] as? String ?? "") }))
        events.deliverPending()
        events.remove(page)
        events.listen(page, .tap({ _ in true }, { _ in trace.append("duplicate") }))
        manager.didReceiveResponse(["type": "order"], responseID: "a")
        events.deliverPending()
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
        events.deliverPending()
        events.remove(first)
        manager.didReceiveResponse([:])
        events.deliverPending()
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
        events.deliverPending()
        manager.clearPendingTaps()
        events.listen(UUID(), .tap({ _ in true }, { _ in ids.append(-1) }))
        events.deliverPending()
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
        events.deliverPending()
        #expect(trace == ["a", "b", "b", "raw", "raw"])
    }

    /// 验证真实异步调度及路由回调内暂停后的恢复，不手动触发分发。 Pause and resume delivery during asynchronous routing.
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
        events.receiveTap(.init(userInfo: [:]), id: nil)
        events.deliverPending()
        #expect(result == 3)
    }

    /// 暂停时只有最后一个独立点击会交付。重复响应和操作按钮不覆盖它。
    /// Only the latest distinct tap survives a pause. Replays and other actions still reach the raw callback.
    @Test func latestDistinctTapWins() {
        let manager = APNsManager()
        let events = manager.events
        var raw: [String] = []
        var routed: [String] = []
        var taps: [String] = []
        manager.onResponse = { info, _, _ in raw.append(info["type"] as? String ?? "") }
        events.listen(UUID(), .route { routed.append($0.type ?? "") })
        events.listen(UUID(), .tap({ _ in true }, { taps.append($0.type ?? "") }))
        for id in ["A", "B", "A"] {
            manager.didReceiveResponse(["type": id], responseID: id)
        }
        manager.didReceiveResponse(["type": "reply"], actionIdentifier: "reply")
        #expect(raw == ["A", "B", "A", "reply"])
        #expect(routed.isEmpty && taps.isEmpty)
        events.setReady(true)
        events.deliverPending()
        #expect(routed == ["B"])
        #expect(taps == ["B"])
    }

    /// 已路由但未匹配的点击也会被替换，旧监听器出现时不补发。 A routed tap can still be superseded.
    @Test func replaceWhileAwaitingListener() {
        let manager = APNsManager()
        let events = manager.events
        var trace: [String] = []
        events.listen(UUID(), .route { trace.append("route " + ($0.type ?? "")) })
        events.setReady(true)
        for id in ["A", "B"] { manager.didReceiveResponse(["type": id]) }
        events.listen(UUID(), .tap({ $0.type == "A" }, { _ in trace.append("old") }))
        events.deliverPending()
        events.listen(UUID(), .tap({ $0.type == "B" }, { _ in trace.append("new") }))
        events.deliverPending()
        #expect(trace == ["route A", "route B", "new"])
    }

    /// 原始回调可以清除本次点击，清除后仍防止同次响应重放。 Clearing a tap preserves deduplication.
    @Test func clearDuringRawCallback() {
        let manager = APNsManager()
        var taps: [String] = []
        manager.events.setReady(true)
        manager.events.listen(UUID(), .tap({ _ in true }, { taps.append($0.type ?? "") }))
        manager.onResponse = { [weak manager] _, _, _ in manager?.clearPendingTaps() }
        manager.didReceiveResponse(["type": "A"], responseID: "a")
        manager.onResponse = nil
        manager.didReceiveResponse(["type": "A"], responseID: "a")
        manager.didReceiveResponse(["type": "B"], responseID: "b")
        #expect(taps == ["B"])
    }

    /// 路由期间到达的新点击须重新路由，不能被旧回调消费。 A replacement must get its own routing pass.
    @Test func replaceDuringRoute() async {
        let events = PushEvents()
        var trace: [String] = []
        events.listen(UUID(), .route { [weak events] note in
            trace.append(note.type ?? "")
            if note.type == "A" {
                events?.receiveTap(.init(userInfo: ["type": "B"]), id: "b")
            }
        })
        events.listen(UUID(), .tap({ _ in true }, { trace.append("tap " + ($0.type ?? "")) }))
        events.setReady(true)
        events.receiveTap(.init(userInfo: ["type": "A"]), id: "a")
        for _ in 0..<100 where trace.count < 3 { await Task.yield() }
        #expect(trace == ["A", "B", "tap B"])
    }

    /// 回调内退出账号后不能交付旧事件。 Replacing the pending tap must invalidate the current match.
    @Test func replaceDuringMatch() {
        let events = PushEvents()
        var result: [String] = []
        events.setReady(true)
        events.listen(UUID(), .tap({ [weak events] note in
            if note.type == "old" {
                events?.clear()
                events?.receiveTap(.init(userInfo: ["type": "new"]), id: nil)
            }
            return true
        }, { result.append($0.type ?? "") }))
        events.receiveTap(.init(userInfo: ["type": "old"]), id: nil)
        events.deliverPending()
        events.deliverPending()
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
        manager.events.deliverPending()
        #expect(raw == 100)
        #expect(taps == 1)
    }

    /// 没有响应 ID 时也只暂存最新一次点击。 Keep only the latest pending tap even without IDs.
    @Test func latestTapWithoutID() {
        let events = PushEvents()
        var result: [Int] = []
        events.listen(UUID(), .tap({ _ in true }, { result.append($0.userInfo["id"] as? Int ?? -1) }))
        for id in 0..<80 { events.receiveTap(.init(userInfo: ["id": id]), id: nil) }
        events.setReady(true)
        events.deliverPending()
        #expect(result == [79])
    }
}

extension PushEventsTests {
    /// 真实调度下，暂停期间只交付最后一次独立点击。 Resume without manually triggering delivery.
    @Test func resumeLatestTap() async {
        let manager = APNsManager()
        let events = manager.events
        var trace: [String] = []
        events.listen(UUID(), .route { trace.append("route " + ($0.type ?? "")) })
        events.listen(UUID(), .tap({ _ in true }, { trace.append("tap " + ($0.type ?? "")) }))
        events.setReady(false)
        for type in ["A", "B", "C", "B"] {
            manager.didReceiveResponse(["type": type], responseID: type)
        }
        await Task.yield()
        #expect(trace.isEmpty)
        events.setReady(true)
        for _ in 0..<100 where trace.count < 2 { await Task.yield() }
        #expect(trace == ["route C", "tap C"])
    }

    /// 原始回调内的新响应不能被外层点击覆盖。 A nested response supersedes the outer tap before routing.
    @Test func replaceDuringRawResponse() {
        let manager = APNsManager()
        var trace: [String] = []
        manager.events.setReady(true)
        manager.events.listen(UUID(), .route { trace.append("route " + ($0.type ?? "")) })
        manager.events.listen(UUID(), .tap({ _ in true }, { trace.append("tap " + ($0.type ?? "")) }))
        manager.onResponse = { [weak manager] info, _, _ in
            let type = info["type"] as? String ?? ""
            trace.append("raw " + type)
            if type == "A" { manager?.didReceiveResponse(["type": "B"], responseID: "b") }
        }
        manager.didReceiveResponse(["type": "A"], responseID: "a")
        #expect(trace == ["raw A", "raw B", "route B", "tap B"])
    }

    /// 已就绪时同一轮的独立点击各交付一次，重复 ID 仅触发原始回调。
    /// Deliver distinct taps immediately while ready and deduplicate only SwiftUI delivery.
    @Test func readyDeliveryAndReplay() {
        let manager = APNsManager()
        var trace: [String] = []
        manager.events.setReady(true)
        manager.events.listen(UUID(), .tap({ _ in true }, { trace.append("tap " + ($0.type ?? "")) }))
        manager.onResponse = { info, _, _ in trace.append("raw " + (info["type"] as? String ?? "")) }
        for type in ["A", "B", "A"] {
            manager.didReceiveResponse(["type": type], responseID: type)
        }
        #expect(trace == ["raw A", "tap A", "raw B", "tap B", "raw A"])
    }
}
