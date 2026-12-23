# ``CryoPush``

在 SwiftUI 应用中按需申请通知权限、注册 APNs 并处理远程通知。

## Overview

### SwiftUI 多页面跳转

在 iOS 上可通过 UIApplicationDelegateAdaptor 显式安装 CryoPushDelegate。
在单个根视图调用 `cryoPush()`，紧接着用 `pushReady(_:)` 控制交付。
全局 `onPushRoute` 选择模块，目标页面使用 `onPushTap(type:)` 或自定义条件消费点击。
`onPushReceive` 仅广播实时消息。订阅随视图出现和消失绑定与移除。

队列在内存中保留最近 64 条未消费点击。切换账号时调用
``APNsManager/clearPendingTaps()``。已有代理时可按下方步骤手动转发。

### 手动接入顺序

1. 在应用目标启用 Push Notifications，通过 SwiftUI 的 UIApplicationDelegateAdaptor 连接应用代理。
2. 启动时先安装 ``APNsManager/onDeviceToken`` 和消息回调，再调用 ``APNsManager/registerForRemoteNotifications()``。
3. 由应用代理将系统结果转给 ``APNsManager/didRegister(deviceToken:)`` 或 ``APNsManager/didFailToRegister(error:)``。
4. 在用户选择开启通知时调用 ``APNsManager/requestAuthorization(options:)``。回到前台时可重新查询 ``APNsManager/authorizationStatus()``。
5. 从通知中心代理转发接收与操作事件。应用自行决定展示方式、去重、路由和后台任务完成时机。

管理器仅在内存保留最近一次成功的令牌。请在每次启动时注册，并由应用将当前令牌交给自己的服务端。

## Topics

### 管理通知

- ``APNsManager``
- ``PushNotification``
