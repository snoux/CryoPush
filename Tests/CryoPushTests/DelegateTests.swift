#if os(iOS)
import Testing
import UIKit
@testable import CryoPush

/// 隔离验证代理转发。 Test delegate forwarding without a host app.
@MainActor
struct DelegateTests {
    /// 后台转发不产生点击或虚报数据更新。 Background delivery must not synthesize taps or claim a fetch.
    @Test func backgroundReceipt() {
        let manager = APNsManager()
        var trace: [String] = []
        manager.onReceive = { trace.append($0["type"] as? String ?? "") }
        manager.onResponse = { _, _, _ in trace.append("tap") }
        let result = CryoPushDelegate.forwardBackground([
            "aps": ["content-available": 1], "type": "order"
        ], to: manager)
        #expect(result == .noData)
        #expect(trace == ["order"])
    }
}
#endif
