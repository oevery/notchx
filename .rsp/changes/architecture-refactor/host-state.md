---
kind: refactor
summary: B · 让活动选择、页面导航、提示和刷新调度共用同一份呈现状态。
---

# Change: architecture-refactor/host-state

## Proposal

让视图、布局和调度共用宿主的同一次内容选择。音乐进度和 Agent 草稿目前会触发宿主更新，解除呈现保持后可见内容与刷新对象也可能脱节。本阶段处理活动、配置、导航、临时提示和交互保持。屏幕几何与模块内部操作分别由窗口和模块负责。

## Spec

### MODIFIED

- Requirement: 按[宿主呈现契约](../../specs/design.md)选择活动。只有影响选择的事实变化才触发活动重算。曲目标识、审批请求身份与内容测量变化各自到达对应消费者。
- Requirement: 显式导航、HUD 返回目标、交互保持和交接由宿主裁决。偏好读写、恢复和撤销使用原偏好域与对应状态所有者。

### Acceptance

#### Scenario: 高频更新留在模块，重要事件仍送达

- GIVEN 音乐正在播放，Agent 已连接，宿主已完成首次订阅
- WHEN 单独推进播放进度或编辑单行草稿，再切歌并连续收到两个不同的审批请求
- THEN 前两项引起的宿主活动更新为零。曲目标识随切歌更新，编辑期间保留用户当前页面与焦点。结束编辑后仍有效的审批按各自 ID 依次可达。

#### Scenario: 释放保持立即恢复正确活动

- GIVEN 音乐符合紧凑展示条件、进度已知且无更高优先级活动，提词器保持呈现且岛已收起
- WHEN 通过快捷键暂停提词器，随后旧 HUD 超时或旧交接回调到达
- THEN 紧凑内容、尺寸输入和调度器的可见模块同步回到音乐，进度刷新随即恢复，迟到回调无法覆盖后续选择。

#### Scenario: 配置变更有明确作用域

- GIVEN 自定义模块顺序、主页槽位和音乐偏好
- WHEN 从菜单切换模块，再从设置恢复和撤销音乐偏好
- THEN 开关、菜单和主页可见性一致，排序与槽位各自保留，撤销还原原有值及缺失键。

## Design

在 [ModulePresentationBridge](../../../App/Application/ModulePresentationBridge.swift) 从实际订阅的来源汇总 `ActivityFacts`，由 [CompactModuleSelection](../../../App/Application/CompactModuleSelection.swift) 处理优先级。首帧、暂停保留到期、来源断开和停用均能更新摘要。审批按 ID 独立送达，连续两个请求即使注意力状态相同也能区分。

[AppState](../../../App/Application/AppState.swift) 协调视图调用。`ModuleConfiguration` 管开关、排序和主页配置，`SettingsRestoreSession` 管恢复与撤销。页面与 HUD 共用选择和返回规则，交互保持与定时取消沿用现有令牌。状态改变后把最新可见性传给 `ModuleRefreshScheduler`，由它判断需要调整的任务。

## Tasks

- [ ] 先收窄音乐和 Agent 订阅，贯通首次加载、有效变化、停用与重启。让选择和布局消费同一份已提交的活动事实。
- [ ] 收拢模块开关、排序、主页配置与偏好恢复，接入菜单、设置和外部偏好变更路径。区分用户配置与运行时临时状态。
- [ ] 整理页面、HUD、显式选择和返回目标的转换。用现有令牌管理控件、拖动、呈现保持和窗口交接，统一更新可见性与取消过期任务。
- [ ] 在 [ModuleOwnershipTests](../../../Tests/ModuleOwnershipTests.swift) 中用真实状态变化检验防重复订阅，单独验证空通知引起的更新为零。补齐保持释放与调度一致性的回归，按实际变化更新契约和调用路径。

## Verify

### Required

- [ ] `ModuleOwnershipTests`、`AgentHostLifecycleTests` 和 `AgentExperienceTests` 的 Core 用例验证无关更新为零、有效变化仅发布一次、旧订阅失效和审批身份。
- [ ] `PresentationBehaviorTests`、`StagedEnhancementTests`、`ModuleRefreshSchedulerTests` 与 `IslandInteractionTests` 的 Core 用例验证活动优先级、提示去重、释放后恢复刷新及迟到交接。
- [ ] `SettingsRestoreTests`、模块排序与工具相关 Core 用例验证域隔离、缺失键、独立排序以及拒绝停用后的状态和重试。

## Blockers

- requires `architecture-refactor/baseline`: 以原有活动选择、刷新和可复现的事件序列区分行为退化与应消除的多余更新。
