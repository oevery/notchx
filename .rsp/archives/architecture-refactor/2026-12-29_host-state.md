---
kind: refactor
summary: B · 让活动选择、页面导航、提示和刷新调度共用同一份呈现状态。
---

# Change: architecture-refactor/host-state

## Proposal

让视图、布局和调度共用宿主的同一次内容选择，消除音乐进度与 Agent 草稿造成的多余更新，并在解除呈现保持时恢复可见模块的刷新。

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
- WHEN 从菜单切换模块，在设置中取消再确认音乐恢复，随后恢复并撤销模块排序
- THEN 开关、菜单和主页可见性一致。音乐恢复只写相应偏好，撤销排序还原原顺序，主页槽位保留。可撤销的偏好组能还原原有值及缺失键。

## Design

在 [ModulePresentationBridge](../../../App/Application/ModulePresentationBridge.swift) 从实际订阅的来源汇总 `ActivityFacts`，由 [CompactModuleSelection](../../../App/Application/CompactModuleSelection.swift) 处理优先级。首帧、暂停保留到期、来源断开和停用均能更新摘要。审批按 ID 独立送达，连续两个请求即使注意力状态相同也能区分。

[AppState](../../../App/Application/AppState.swift) 将同一次选择交给布局和调度。[IslandNavigation](../../../App/Application/IslandNavigation.swift) 将 HUD 覆盖在原选择上，替换提示时保留原目标，停用时同步清理失效目标。`ModuleConfiguration` 管开关、排序和主页配置。按 [SettingsRestoreSession](../../../App/Settings/SettingsRestore.swift) 的原事务范围验收，模块恢复可取消确认，排序、动画和尺寸恢复可撤销。

## Tasks

- [x] 桥接只观察活动所需字段，首次订阅同步取值，停用撤回。曲目标识与审批身份独立传递。
- [x] 模块开关、顺序和主页槽位共用配置。菜单、设置与外部写入经过同一停用检查，按原偏好域恢复。
- [x] 页面选择与 HUD 合并到 `IslandNavigation`。交互、拖动和交接仍按所有者取消，保持改变时立即提交可见性。
- [x] 替换空通知驱动的测试，补齐切歌、连续审批、停用重订及快捷键暂停回归。同步宿主契约和调用路径。

## Verify

### Required

- [x] `mise run test` 共 461 项，458 通过，3 项按条件跳过。`ModuleOwnershipTests`、`AgentHostLifecycleTests` 与 `AgentExperienceTests` 的 Core 项通过。4 项定向用例以 `-test-iterations 3` 重放，12 次通过。每组 5 次进度和草稿各产生 0 次宿主发布，空通知为 0，有效切换为 1，两个审批 ID 依次可达。
- [x] 同次 Core 的 `PresentationBehaviorTests`、`StagedEnhancementTests`、`ModuleRefreshSchedulerTests`、`IslandInteractionTests` 和 `TeleprompterSessionTests` 通过。快捷键暂停时音乐定时器数为 1 → 0 → 1，过期 HUD 与交接未改写新选择。
- [x] 同次 Core 的 `SettingsRestoreTests`、排序与工具用例通过。音乐恢复保留顺序和槽位，排序撤销恢复原值，组撤销保留缺失键，拒绝停用后可重试。

### Conclusions

- 计数取自真实宿主状态的发布，覆盖受控播放与会话输入。引擎专项和显式 Desktop 连接不在本阶段 Core 运行条件内。菜单点击、真实焦点及界面效果归 Group 真机验收。

## Blockers

- requires `architecture-refactor/baseline`: 以原有活动选择、刷新和可复现的事件序列区分行为退化与应消除的多余更新。
