import UserNotifications
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#else
#error("CryoPush 仅支持 iOS 和 macOS 应用")
#endif

/// 将系统框架的入口集中在主执行器，避免测试时访问真实通知中心。 Isolate platform calls on the main actor so tests can avoid the real notification center.
@MainActor
struct NotificationSystem {
    /// 读取通知中心当前的授权状态。 Read the current authorization status.
    let status: @MainActor () async -> UNAuthorizationStatus

    /// 传入所需权限，返回系统是否允许，保留系统错误。 Request the supplied permissions and propagate errors.
    let authorize: @MainActor (UNAuthorizationOptions) async throws -> Bool

    /// 向当前应用发起注册请求，结果由应用代理接收。 Start registration and deliver results to the app delegate.
    let register: @MainActor () -> Void

    /// 将已归一化的非负数量写入应用角标。 Apply a normalized nonnegative count.
    let badge: @MainActor (Int) async throws -> Void

    /// 创建真实系统操作。仅在执行对应闭包时访问应用及通知中心。 Access application and notification center singletons only when their operations run.
    static var live: Self {
        Self(
            status: {
                await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            },
            authorize: { options in
                try await UNUserNotificationCenter.current().requestAuthorization(options: options)
            },
            register: {
                #if os(iOS)
                UIApplication.shared.registerForRemoteNotifications()
                #elseif os(macOS)
                NSApplication.shared.registerForRemoteNotifications()
                #endif
            },
            badge: { count in
                if #available(iOS 16, *) {
                    try await UNUserNotificationCenter.current().setBadgeCount(count)
                } else {
                    #if os(iOS)
                    /// iOS 15 仅提供同步角标属性，无法获取写入错误。 The synchronous iOS 15 setter reports no errors.
                    UIApplication.shared.applicationIconBadgeNumber = count
                    #endif
                }
            }
        )
    }
}
