import Foundation
import Testing
import UserNotifications
@testable import CryoPush

/// 每个用例单独创建管理器，无需系统权限、签名或网络。 Isolate each test from platform services.
@MainActor
struct CryoPushTests {
    /// 用于检查错误是否被原样传递的模拟故障。 Model a system error for propagation tests.
    enum Failure: Error {
        /// 表示模拟系统调用失败。 Simulate an unavailable operation.
        case unavailable
    }

    /// 验证授权选项、拒绝结果、实时状态查询以及独立注册。 Verify denial, options, live status and independent registration.
    @Test func authorizationAndRegistration() async throws {
        var requests: [UNAuthorizationOptions] = []
        var registrations = 0
        var status = UNAuthorizationStatus.notDetermined
        let manager = APNsManager(system: .init(
            status: { status },
            authorize: { requests.append($0); status = .denied; return false },
            register: { registrations += 1 },
            badge: { _ in }
        ))
        #expect(await manager.authorizationStatus() == .notDetermined)
        let granted = try await manager.requestAuthorization()
        #expect(!granted)
        #expect(await manager.authorizationStatus() == .denied)
        _ = try await manager.requestAuthorization(options: [.provisional])
        #expect(requests == [[.alert, .sound, .badge], [.provisional]])
        #expect(registrations == 0)
        manager.registerForRemoteNotifications()
        #expect(registrations == 1)
    }

    /// 验证任意长度、前导零、重复注册、失败保留和令牌轮换。 Check encoding, duplicates, failure and rotation.
    @Test func tokenLifecycle() {
        let manager = APNsManager()
        var tokens: [Data] = []
        var failure: Failure?
        manager.onDeviceToken = { [weak manager] token in
            #expect(manager?.deviceToken == token)
            tokens.append(token)
        }
        manager.onRegistrationFailure = { failure = $0 as? Failure }
        #expect(manager.deviceTokenString == nil)
        let first = Data([0, 10, 255])
        manager.didRegister(deviceToken: first)
        manager.didRegister(deviceToken: first)
        manager.didFailToRegister(error: Failure.unavailable)
        #expect(failure == .unavailable)
        #expect(manager.deviceTokenString == "000aff")
        manager.didRegister(deviceToken: Data([1]))
        #expect(manager.deviceTokenString == "01")
        #expect(tokens == [first, first, Data([1])])
    }

    /// 验证接收和操作各自独立，保留嵌套载荷与文本回复。 Keep nested content and replies on separate channels.
    @Test func notificationEvents() {
        let manager = APNsManager()
        let payload: [AnyHashable: Any] = ["aps": ["badge": 3], "id": "abc"]
        var received: [Int] = []
        var actions: [String] = []
        var replies: [String?] = []
        manager.onReceive = { info in
            received.append((info["aps"] as? [String: Int])?["badge"] ?? -1)
        }
        manager.onResponse = { info, action, text in
            #expect(info["id"] as? String == "abc")
            actions.append(action)
            replies.append(text)
        }
        manager.didReceiveRemoteNotification(payload)
        #expect(actions.isEmpty)
        manager.didReceiveResponse(payload)
        manager.didReceiveResponse(payload, actionIdentifier: "reply", userText: "收到")
        #expect(received == [3])
        #expect(actions == [UNNotificationDefaultActionIdentifier, "reply"])
        #expect(replies == [nil, "收到"])
    }

    /// 验证正数、负数归零和主动清除均传入正确数量。 Check normalization and badge removal.
    @Test func badgeCounts() async throws {
        var counts: [Int] = []
        let manager = APNsManager(system: .init(
            status: { .authorized }, authorize: { _ in true }, register: {},
            badge: { counts.append($0) }
        ))
        try await manager.setBadgeCount(8)
        try await manager.setBadgeCount(-1)
        try await manager.clearBadge()
        #expect(counts == [8, 0, 0])
    }

    /// 验证授权失败和角标失败不会被吞掉。 Propagate authorization and badge errors.
    @Test func systemErrors() async {
        let manager = APNsManager(system: .init(
            status: { .denied }, authorize: { _ in throw Failure.unavailable },
            register: {}, badge: { _ in throw Failure.unavailable }
        ))
        await #expect(throws: Failure.unavailable) { try await manager.requestAuthorization() }
        await #expect(throws: Failure.unavailable) { try await manager.clearBadge() }
    }
}
