# ``CryoPush``

在 SwiftUI 应用中按需申请通知权限、注册 APNs 并处理远程通知。

Register with APNs, request permissions and handle notifications in SwiftUI.

## Overview

### 安装与验证 / Install and verify

Xcode 添加 `https://github.com/snoux/CryoPush.git`，选择正式版 1.0.2。
在 iOS 上安装默认代理后，将以下代码放入根视图。点击按钮应输出 order，无需真实推送。

Add `https://github.com/snoux/CryoPush.git` at version 1.0.2 in Xcode.
With the iOS bridge installed, use this root view. Tapping the button prints order without sending a push.

```swift
Button("Test") {
    APNsManager.shared.didReceiveResponse(["type": "order"])
}
.cryoPush()
.onPushTap(type: "order") { _ in print("order") }
```


### SwiftUI 多页面跳转 / Route taps

在 iOS 上可通过 UIApplicationDelegateAdaptor 显式安装 CryoPushDelegate。
在单个根视图调用 `cryoPush()`，紧接着用 `pushReady(_:)` 控制交付。
全局 `onPushRoute` 选择模块，目标页面使用 `onPushTap(type:)` 或自定义条件消费点击。
`onPushReceive` 仅广播实时消息。订阅随视图出现和消失绑定与移除。

从 1.0.2 起，只暂存最新一次未消费的通知主体点击。
即使已调用 `onPushRoute`，尚未交给 `onPushTap` 的点击仍可被新点击替换。
最近 64 个响应标识仅用于去重，原始回调仍接收每次响应。切换账号时调用
``APNsManager/clearPendingTaps()``。已有代理时可按下方步骤手动转发。

Opt into CryoPushDelegate using UIApplicationDelegateAdaptor on iOS. Apply `cryoPush()` followed by `pushReady(_:)` to one root.
Use onPushRoute for module selection and onPushTap for page navigation. Active onPushReceive subscriptions get live events only.
Starting in 1.0.2, SwiftUI keeps only the latest unconsumed body tap,
even after routing. SwiftUI uses the last 64 response IDs for deduplication. The raw callback receives every response.
Call `clearPendingTaps()` when switching accounts.

### 手动接入顺序 / Forward callbacks

1. 在应用目标启用 Push Notifications，通过 SwiftUI 的 UIApplicationDelegateAdaptor 连接应用代理。
2. 启动时先安装 ``APNsManager/onDeviceToken`` 和消息回调，再调用 ``APNsManager/registerForRemoteNotifications()``。
3. 由应用代理将系统结果转给 ``APNsManager/didRegister(deviceToken:)`` 或 ``APNsManager/didFailToRegister(error:)``。
4. 在用户选择开启通知时调用 ``APNsManager/requestAuthorization(options:)``。回到前台时可重新查询 ``APNsManager/authorizationStatus()``。
5. 从通知中心代理转发接收与操作事件。应用自行决定展示方式、去重、路由和后台任务完成时机。

管理器仅在内存保留最近一次成功的令牌。请在每次启动时注册，并由应用将当前令牌交给自己的服务端。

Enable Push Notifications. Bind token and event callbacks before registering on each launch. Forward registration success or failure, delivery and responses through your delegate. Upload the in-memory token from your app. Request permission on user action and refresh status on return from Settings. The app owns presentation, business deduplication, navigation and background completion.

### 排查 / Troubleshoot

收不到点击时检查代理和就绪开关。授权被拒后引导用户前往系统设置。
For missing taps, check the delegate and readiness gate. Direct users to Settings after denial.

## Topics

### 管理通知 / Manage notifications

- ``APNsManager``
- ``PushNotification``
