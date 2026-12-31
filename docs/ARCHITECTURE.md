# 架构与所有权

[宿主契约](../.rsp/specs/design.md)说明各层负责什么。这里按运行时的调用顺序定位实现。应用从 `NotchX.xcodeproj` 构建，Swift 宿主、内置自动化和 Agent 桥接程序各有独立入口。

## 宿主与模块

[AppDelegate](../App/Application/AppDelegate.swift) 根据完成标记进入引导或直接初始化。[引导窗口](../App/Onboarding/OnboardingWindowController.swift)持有当前步骤和[本地示例](../App/Onboarding/IslandDemo.swift)的页面，关闭、最小化与切页都取消延时交互。系统设置命令与重新打开事件经 `requestSettings()` 路由，引导结束后与菜单、岛内齿轮共用[原生设置窗口](../App/Settings/SettingsWindowController.swift)。

1. 首次完成与常规启动共用 `bootstrapApp()`。`initializeManagers()` 连接宿主事件、自动化与权限观察，再创建岛窗口。退出时先撤销宿主监听和待处理的偏好更新，隐藏岛并释放菜单，再停止自动化、呈现订阅、原生服务和公共调度器。
2. [ModuleConfiguration](../App/Application/ModuleConfiguration.swift) 持有开关、顺序和主页三槽。`ModuleType.definition` 声明管理器类型、默认开关、设置标题、轮换、侧槽和主页能力。设置和菜单经 `AppState.setModuleEnabled` 写入，外部偏好经 `reloadModulePreferences()` 合并。两条路径共用停用检查和启停操作。状态栏图标随偏好显示和隐藏，菜单在打开时读取语言、顺序、开关、退出快捷键和当前导航条件。
3. `AppDelegate.activateModules` 先让 [ModulePresentationBridge](../App/Application/ModulePresentationBridge.swift) 协调订阅、连接事件，再让 [NativeModuleRegistry](../App/Application/NativeModuleRegistry.swift) 合并模块和 [AutomationServiceDemand](../App/Automation/AutomationRule.swift) 中的规则需求。注册表按使用者差异启停，分别判断 Wi-Fi 信号、规则监听、蓝牙授权和原生供电复用。
4. [ModuleRefreshScheduler](../App/Utilities/ModuleRefreshScheduler.swift) 根据 `AppState.refreshEnergyState()` 给出的页面、活动和可见性调整刷新。区分调度回调耗时和后续异步请求耗时。排查停用后仍有工作时，先看剩余使用者，再检查模块持有的令牌。

## 通知

[NotificationManager](../App/Modules/Notifications/NotificationManager.swift) 随通知模块启停。业务模块通过宿主的 `notificationFeed?.post` 投递[内部事件](../App/Modules/Notifications/NoticeEvent.swift)。后续受信任插件沿用编译期注册方式，在宿主声明事件种类与可用动作，按种类和业务 ID 更新同一条记录。宿主统一处理投递偏好、暂停、去重与历史。自动化只消费新产生的动作回执和引擎状态变化。[宿主桥接](../App/Application/ModulePresentationBridge.swift)订阅智能体插件的权限请求、客户端通知和轮次事件。通知动作携带当次会话身份，经宿主核对后打开原客户端。

[IslandWindowController](../App/Window/IslandWindowController.swift) 优先选择指针所在屏幕的可见岛体。[悬浮面板](../App/Window/NotificationPanelController.swift)跟随宿主的空间与录屏偏好。岛内提示绑定目标视口，其他屏幕保持紧凑。进入完整页或失去有效显示目标时收起。岛内提示和[历史列表](../App/Modules/Notifications/NotificationExpandedView.swift)共享预览处理与业务动作。内部提醒无需额外启动 HS2。其他应用的通知由 macOS 原生处理。

## 内置自动化

以「音量提示已关闭，规则仍能调音量」为例。`NativeModuleRegistry.owners` 中的规则可以继续持有系统输出。`ModulePresentationBridge.connectEvents()` 负责解除 HUD 回调并停止应用音量会话。沿以下路径定位规则生效或被阻止的原因。

| 要确认的事实 | 代码入口 |
| --- | --- |
| 保存了哪条规则，哪些条件需要观察 | [AutomationSettingsView](../App/Settings/AutomationSettingsView.swift) → [AutomationEditor](../App/Settings/AutomationEditor.swift) → [AutomationRule](../App/Automation/AutomationRule.swift) → [AutomationStore](../App/Automation/AutomationStore.swift) |
| 规则订阅、时段、工具暂停和供电如何进入请求 | [AutomationController](../App/Automation/AutomationController.swift) 的 `reconfigure` 先接好网络与输出消费者，`inputs` 合入预览、USB 列表与设备电量，`refresh` 提交当前条件 |
| 引擎为何启动、重连或停止 | [AutomationSession](../App/Automation/AutomationSession.swift) → [AutomationChannel](../App/Automation/AutomationChannel.swift) → [AutomationEntry](../Automation/Entry/AutomationEntry.swift) |
| 哪些规则匹配，哪条拥有动作优先级 | [NotchX.js](../Automation/Builtins/NotchX.js) 返回快照，宿主经 `accept` 交给 [AutomationPolicy](../App/Automation/AutomationPolicy.swift) |
| 音量是否写入、回读、被手动覆盖或恢复 | [AutomationActions](../App/Automation/AutomationActions.swift) → [VolumeManager](../App/Modules/SystemHUD/VolumeManager.swift) |
| 闲置何时到期，在哪里复查输入 | [IdleLockSchedule](../App/Automation/IdleLockSchedule.swift) → `requestIdleLock` → `NotchX.js` 的 `screenState` |

条件未知、跨时段、重连与动作回执的处理见[自动化契约](../.rsp/specs/automation.md)。上游修订和构建副本见[开发手册](DEVELOPMENT.md#内置自动化)。

## 权限、偏好与本地化

- [PermissionState](../App/Utilities/Permissions.swift) 汇总系统回读。蓝牙和位置变化分别协调设备监听和 Wi-Fi 身份。应用激活、日历设置或岛内日历重新可见、指针返回可见日历、离开系统设置及访问授权变化经 [CalendarManager](../App/Modules/Calendar/CalendarManager.swift) 的 `refreshAccessStatus()` 检查访问状态。事件库通知单独触发目录与事件重载。
- [SettingsRestore](../App/Settings/SettingsRestore.swift) 管理恢复范围、确认和撤销。`AppState.synchronizeRestoredPreferences` 将结果交还对应状态所有者。切换偏好域、数值编辑、翻译和真实窗口控件见[设置组件](SETTINGS.md)。
- [L10n](../App/Localization/L10n.swift) 与根视图共用语言偏好。内置文案来自 `App/Resources` 的中英文目录，外部文本按原值显示。

## 呈现与交互

- `ModulePresentationBridge` 从当前订阅的播放器与 Agent 汇总 `ActivityFacts`。[AppState](../App/Application/AppState.swift) 在摘要变化时通过 [CompactModuleSelection](../App/Application/CompactModuleSelection.swift) 决定活动。同一选择进入 [IslandLayout](../App/Application/IslandLayout.swift) 和 `IslandActivityState`。排查封面切换和权限提醒时，分别看 `playbackArtworkTrackID` 和 `AgentManager.onEvent`。
- [IslandNavigation](../App/Application/IslandNavigation.swift) 保存页面选择和临时 HUD。切换提示只替换覆盖内容，导航或收起结束提示。交互令牌、窗口交接和计时取消由 `AppState` 协调。
- [IslandWindowController](../App/Window/IslandWindowController.swift) 按显示器 ID 管理面板，协调空间、全屏隐藏和共享指针采样。每块面板的 [IslandViewport](../App/Window/IslandViewport.swift) 将本屏几何、当前页自然尺寸和宿主选择交给 `IslandLayout`，同一结果用于绘制、窗口、悬停与暂存架拖入。侧槽选项看 `hasNotchedTarget`，触觉反馈看当前命中区域。
- [IslandContainerView](../App/Views/IslandContainerView.swift) 上报本屏绘制目标与完成令牌，按 `IslandContentScope` 停用退场页。反向动画时检查该屏的保留视口和最新令牌，切页后弹回旧状态时核对 [IslandInteraction](../App/Application/IslandInteraction.swift) 的所有者、交接类型和返回标签。
- [ModuleContent](../App/Views/ModuleContent.swift) 统一选择提示与完整页的模块视图和滚动方式。[IslandPageLayout](../App/Views/Shared/IslandPageLayout.swift) 按目标宽度测量正文与固定操作。Agent 的正文与顶部操作栏共用这条测量路径。`IslandViewport` 按提示模块或完整页标签及目标宽度校验回报，窗口停用时清除测量。
- 紧凑内容与槽位从 [CompactView](../App/Views/CompactView.swift) 查起。[主页](../App/Home/HomeScreenView.swift) 和[设置预览](../App/Home/HomeLayoutPreferences.swift)共用 `ModuleConfiguration.homeLayout` 解析槽位，按本屏可用宽度分配列宽。[音乐卡片与详情](../App/Modules/NowPlaying/PlaybackContent.swift)从 `HomeMusicPresentation` 取展示值，通过 `presentNowPlaying` 导航。[CompactModuleSelection](../App/Application/CompactModuleSelection.swift) 按活动层级和模块顺序选取内容，`activateIslandEntry` 处理悬停和点按。[顶栏](../App/Views/FullExpandedView.swift) 从 `enabledModulesInOrder` 生成常用区和菜单。[SwipeDetector](../App/Gestures/SwipeDetector.swift) 与岛面拖动共享本屏局部操作区域。
- [ModuleSettingsView](../App/Settings/ModuleSettingsView.swift) 负责列表、详情路由与恢复事务。各模块详情使用业务管理器或明确传入的偏好绑定，音量与电池直接复用 `IslandEventSettings`。主页槽位见 [HomeLayoutPreferences](../App/Home/HomeLayoutPreferences.swift)。
- [ModuleManagementList](../App/Settings/ModuleManagementList.swift) 经拖动容器调用 `AppState.moveModules`。偏好持久化与拖动状态分别定位。[排序组件](REORDERING.md)

## 模块会话与取消

- [NowPlayingManager](../App/Modules/NowPlaying/NowPlayingManager.swift) 选择来源，按播放器确认命令、播放模式和进度。[MediaRemoteAdapter](../App/Modules/NowPlaying/MediaRemoteAdapter.swift) 从应用包的 `Contents/Resources/MediaRemoteAdapter/` 读取脚本与框架，同文件的 `MediaRemoteStream` 管子进程、管道和重连。字节分帧在 `MediaRemoteStream.swift`，快照合并在 `MediaRemoteProtocol.swift`。脚本补查与封面替换分别看 [NowPlayingScriptSource](../App/Modules/NowPlaying/NowPlayingScriptSource.swift) 和 [PlaybackArtworkLoader](../App/Modules/NowPlaying/PlaybackArtworkLoader.swift)。
- [ShelfStore](../App/Modules/Shelf/ShelfStore.swift) 处理条目、撤销与串行删除。[ShelfDropSession](../App/Modules/Shelf/ShelfDropSession.swift) 持有导入进度和待提交文件，[ShelfExportSession](../App/Modules/Shelf/ShelfExportSession.swift) 准备导出副本并持有租约。[ShelfPresentation](../App/Modules/Shelf/ShelfPresentation.swift) 协调文件面板、共享与 Quick Look。历史条目的所有权由 `ShelfItem` 解码时判定，删除前经 [ShelfFileStorage](../App/Modules/Shelf/ShelfFileStorage.swift) 复核。暂存架直接解析原引用。[NativeStoragePaths](../App/Utilities/NativeStoragePaths.swift) 是独立的旧目录迁移工具，当前模块均未调用。
- 提词器文稿与阅读恢复由 [TeleprompterSessionStore](../App/Modules/Teleprompter/TeleprompterSessionStore.swift) 和 `TeleprompterManager` 配合。模块管理设备、识别和快捷键，`AppState.presentTeleprompter` 接收恢复、播放与释放请求。[原生模块契约](../.rsp/specs/modules.md)
- [AgentManager](../App/Modules/Agent/AgentManager.swift) 通过 [MagpieClient](../App/Modules/Agent/MagpieClient.swift) 读取模型请求与用量。[活动列表](../App/Modules/Agent/AgentActivity.swift)按来源和原始会话 ID 关联 Magpie CLI 摘要，[今日用量](../App/Modules/Agent/AgentUsageView.swift)使用网关分时数据和分组汇总。[智能体设置](../App/Modules/Agent/AgentAlertSettings.swift)串行提交客户端开关变更，[Magpie CLI 接入](../App/Modules/Agent/MagpiePlugin.swift)读取最新目标并回查写入结果。[Magpie 插件](../App/Resources/Magpie/notchx-alerts) 分发的命令调用[随包桥接程序](../Helpers/NotchXAgentBridge/main.swift)，权限提醒独立于网关。[事件与跳转](../.rsp/specs/agent.md)

## 验证边界

[按场景选择测试](DEVELOPMENT.md#选择验证入口) · [真机验收清单](ACCEPTANCE.md) · [第三方来源与许可](../THIRD_PARTY_NOTICES.md)
