---
kind: refactor
summary: E · 按屏幕独立计算布局，让岛、主页和设置只消费各自需要的状态。
---

# Change: architecture-refactor/window-layout

## Proposal

让共享业务状态的窗口按各自屏幕布局，整理岛、主页与设置的视图输入。各面板原先只独立定位，内容和尺寸由一块优先屏幕决定。现由对应窗口管理几何、测量、命中范围和动画视口。视觉方案和新增交互留到改版阶段。

## Spec

### MODIFIED

- Requirement: 落实[宿主的多屏与呈现契约](../../specs/design.md)。每屏以同一次活动选择和本屏几何计算内容、侧槽、工具栏、视口与输入区域。用户选择与业务来源跨屏共享。
- Requirement: 退出中的内容立即结束输入和页面工作。只有当前过渡的所有参与窗口完成或移除后才收紧视口。设置、主页与模块视图通过既有配置和宿主操作入口协作。

### Acceptance

#### Scenario: 刘海屏与普通屏同时显示

- GIVEN 选择所有显示器，一块屏幕有刘海，另一块屏幕无刘海且可用高度不同
- WHEN 展示紧凑音乐、进入主页并打开高度变化的 Agent 详情
- THEN 两屏选择一致。刘海屏按本屏缺口避让并按偏好显示侧槽，普通屏使用宽紧凑布局和内联工具栏。各自的测量、可用高度与命中框相符，业务订阅只有一份。

#### Scenario: 动画反向、拔屏与旧回调

- GIVEN 两个窗口都参与展开动画
- WHEN 提前收起、移除一块屏幕并收到旧动画完成回调
- THEN 存续窗口保留足够的视口直到最新过渡完成。移除或隐藏窗口退出指针区域，旧回调无法提前收紧窗口、恢复旧页或遗留交互保持。

#### Scenario: 同一配置作用于不同入口

- GIVEN 主页有音乐卡片，用户已关闭紧凑音乐，并在设置中调整了侧槽和主页配置
- WHEN 从主页进入播放页，在设置中先取消再确认恢复音乐偏好，另行恢复模块排序并撤销
- THEN 主页仍能打开播放页。取消保留音乐设置，确认后紧凑音乐恢复默认值。撤销只还原排序，侧槽与主页配置保留，旧编辑草稿失效。

## Design

[IslandWindowController](../../../App/Window/IslandWindowController.swift) 沿用按显示器 ID 管理的面板和共享指针采样。每块面板持有一个 [IslandViewport](../../../App/Window/IslandViewport.swift)。它把本屏几何和 Agent 自然高度与宿主选择合成 [IslandLayout](../../../App/Application/IslandLayout.swift)，供 AppKit、[IslandContainerView](../../../App/Views/IslandContainerView.swift)、悬停与拖入共用。侧槽设置看全部目标，触觉反馈看实际命中的屏幕。

过渡前按窗口保留旧视口与目标需要的空间。宿主核对每个活动窗口已收到目标，并由 `IslandTransitionCompletions` 核对各自最新的完成令牌。`IslandContentScope` 关闭退场页的输入。Agent 以可见页面、列表操作和编辑令牌保护其他窗口的在途交互。

宿主解释表面点按和横向手势，主页读取已经筛选的槽位和单位偏好。模块列表、详情路由与恢复事务留在 [ModuleSettingsView](../../../App/Settings/ModuleSettingsView.swift)，详情读取现有管理器或传入的业务绑定。音乐偏好沿用确认与取消，撤销适用于排序、动效和紧凑尺寸。

## Tasks

- [x] 以每块面板的屏幕、视口和 Agent 高度替代单一优先屏与共享测量，覆盖创建、切屏、隐藏、移除和重显。
- [x] 让窗口、绘制、命中和拖入共用本屏布局，保护反向动画、未收到新目标的窗口和迟到的交接回调。
- [x] 统一岛表面手势和主页布局，沿用已有页签裁决。模块设置保留列表、路由和恢复入口，业务详情绑定原有偏好与管理器。
- [x] 增加混合屏和移除窗口回归，更新宿主及 Agent 契约、架构导航和真机清单。

## Verify

### Required

- [x] `PresentationBehaviorTests` 用 1440 × 900 刘海屏和异原点、可用高度 440 pt 的普通屏，验证同一音乐选择、缺口、侧槽开关、内联栏、顶部间距、视口、指针与拖入范围。外屏测量 360 pt 后窗口高 428 pt，内屏保持 239 pt。原实现会将内屏推到 459 pt。
- [x] `mise run test` 的 Core 共 468 项，465 项通过，按条件跳过 3 项。`IslandMotionTests`、`IslandInteractionTests` 与新增用例覆盖反向过渡、拔屏、旧令牌、拖入保持和窗口交接。Agent 编辑、双屏、排序、手势、草稿与交接 8 项定向各 3 轮通过。
- [x] 音乐卡片由 `HomeMusicPresentation` 提供展示值，点击调用 `presentNowPlaying`。紧凑视图按本屏 `IslandLayout` 选槽位。设置恢复测试确认取消和确认音乐偏好、排序撤销、侧槽和主页隔离以及过期编辑失效。面板持有独立视口，继续共用宿主业务来源。重新生成工程并核对 7 个新增宿主源、2 个新增 Core 用例，`mise run check` 通过。

### Optional

- [ ] 明确安排桌面验证后运行 `mise run test:ui`，检查窗口反向动画、指针、原生浮层、焦点和中英文宽窄设置布局。实体混合屏效果归 Group 真机验收。

### Conclusions

- 跨屏结果来自原生 Core 的合成几何、真实布局与交互状态。桌面窗口及物理显示器的输入与视觉效果待单独验收。

## Blockers

- requires `architecture-refactor/host-state`: 各窗口需要一致的内容选择、导航与交接结果，才能独立计算布局并正确释放旧页面。
