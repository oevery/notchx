---
kind: group
---

# Change Group: architecture-refactor

## Goal

- 在界面改版前理清宿主、11 个原生模块、窗口与自动化的协作边界。
- 用现有入口检验可维护性。调整音乐卡片只需改视图和布局，常规模块通过编译期目录和视图路由接入，音量与锁屏共用条件和调度、分别裁决动作。

## Scope

### 目标架构

| 归属 | 输入、决定与输出 |
| --- | --- |
| 应用与配置 | `AppDelegate` 组装运行时，模块目录声明能力。设置、菜单和恢复操作写入同一份配置，各偏好只由一处持有。`AppState` 协调现有调用入口。 |
| 呈现与交互 | 模块提供活动摘要和一次性请求。宿主结合用户选择、临时提示、交互保持和窗口交接决定显示内容，把同一结果交给视图、布局和刷新调度。 |
| 窗口与视图 | AppKit 按屏幕提供几何、视口、焦点与输入。SwiftUI 按所在窗口的布局渲染，回报操作和测量值。所有窗口共享业务状态和导航。 |
| 原生模块与系统服务 | 模块持有业务数据、操作和取消。宿主合并模块、可见页面与规则的需求，按差异启停服务。最后一个使用者离开时释放资源。 |
| 自动化 | Swift 持有规则、优先级、时钟和动作回执。随包 HS2 按需提供事实、匹配条件并执行获准的锁屏请求。系统音量由宿主统一写入。 |

从[当前调用路径](../../../docs/ARCHITECTURE.md)逐项迁移。界面视觉改版、新功能、历史功能取舍与发布另行安排。

## Shared Constraints

- 遵循[工程约定](../../../AGENTS.md)和[已采纳的 HS2 决策](../../specs/decisions/embedded-hammerspoon.md)。沿用单工程、编译期注册和受信任的随包引擎。
- 优先用现有类型和系统接口。出现实际重复、生命周期冲突或需要隔离的副作用时才拆分。能用已有模块验证的设计，直接走原有入口。文件数、行数和单例数量只用于定位问题。
- 每次迁移沿正常入口替换一处职责，同时移除对应旧存储或订阅。保留模块 ID、偏好键、文件所有权、规则格式和原会话身份。每批可单独验证、回退。
- 按[开发与验证](../../../docs/DEVELOPMENT.md)选取原生 XCTest。Swift 清单或测试分组变化时重新生成工程并检查差异。DesktopUI 仅在明确要求时运行，真实权限、输入、设备和多屏由用户按[真机清单](../../../docs/ACCEPTANCE.md)验收。

## Slices

- `architecture-refactor/baseline`: A · 固定行为与资源开销的可重复对照。
- `architecture-refactor/host-state`: B · 统一活动选择、导航、交互和偏好归属。
- `architecture-refactor/shared-services`: C · 按使用者合并系统服务需求，按权限变化刷新。
- `architecture-refactor/native-modules`: D · 核对全部 11 个模块，拆开业务操作与宿主呈现。
- `architecture-refactor/window-layout`: E · 让各屏独立布局，统一岛、主页和设置的视图输入。
- `architecture-refactor/integration`: F · 清理迁移遗留，验证旧数据、整机开销和集成候选。

## Completion Conditions

- [x] Integration: 活动切换。在同一候选上串联音乐播放、Agent 编辑与审批、提词器保持和释放。核对用户操作期间的页面保护、释放后的内容、窗口尺寸与刷新对象，记录候选、输入和结果。
- [x] Integration: 服务共享。关闭连接模块和音量 HUD，重新进入匹配网络时受控音量只写入一次。启用 HUD 并在双屏展示音量详情，移除一屏后另一屏仍可用。退出详情并关闭 HUD 后规则继续生效，最后停用唯一规则时释放监听并退出引擎。记录同一候选的联合验证证据。
- [ ] 核对旧数据和正常入口。按基线条件配对比较首次可交互时间、CPU、唤醒频率、内存及动作回读，确认已处理可重复的退化。记录样本条件和结果。
- [ ] 用户在目标设备核对混合屏布局、窗口焦点及受影响的权限与真实动作，记录设备、构建和结果。受控测试、桌面测试与真机证据分别标明适用范围。

### 联合验证记录

2026-12-29，候选为 `architecture-refactor/integration` 交付的源码与测试，构建输入 SHA-256 前缀 `b70cefc20b78c169`。以下两项均在 macOS 27.3.1、Xcode 27.3 的原生测试宿主上重放三轮。结果包位于本机 `build/architecture-baseline.mpG5whSG/`。

- **活动切换**。在 [AgentExperienceTests](../../../Tests/AgentExperienceTests.swift) 中，1440 × 900 合成屏含 180 × 32 pt 刘海。音乐播放时紧凑窗口为 280 × 36 pt。编辑 A 的草稿时，B 的两条审批保留 A 的选择，结束编辑后按不同 ID 依次呈现，窗口高 239 pt，草稿仍在。清空审批后回到音乐，经典提词器播放并收岛时为 200 × 36 pt。通过快捷键夹具暂停后，窗口恢复原位置和尺寸，音乐进度定时器在保持前、保持中、释放后分别为 1、0、1。见 `f-regressions.xcresult`。
- **服务共享**。在 [AutomationTests](../../../Tests/AutomationTests.swift) 中用包内 HS2、旧版单条 Wi-Fi 规则和受控输出。关闭连接与 HUD 后首帧写入 0 次，离网再入仅写入并确认一次 20%。打开 HUD，经音量提示进入两个离屏 SwiftUI 详情，扫描定时器为 1，移除一屏后另一屏保留控件与唯一计时器，收岛后任务为 0。关闭 HUD 后原进程继续识别离网。停用规则与重新启用后主动退出两条路径均释放网络和音频订阅，原 PID 消失，动作重放 0 次。见 `f-automation.xcresult`。

[基准与三组输入](../../archives/architecture-refactor/2026-12-29_baseline.md#整机配对条件)及[真机清单](../../../docs/ACCEPTANCE.md)供后续验收。基准镜像来自干净的 `6296cde`，存放在结果目录的 `baseline-6296cde/`。用构建 JSON 中的 `source_commit` 区分同版本、同签名的两份镜像。

## Durable Outcomes

- Current facts: 实施后按实际变化更新[宿主](../../specs/design.md)、[原生模块](../../specs/modules.md)、[自动化](../../specs/automation.md)和 [Agent](../../specs/agent.md)契约。调用路径归架构手册，操作与验收步骤归对应指南。
- Lasting rationale: 引擎选型沿用现有决策。确有新的长期取舍时，将理由写入 `.rsp/specs/decisions/`。阶段结果归各 Change，跨阶段证据归本 Brief。

## Blockers

None
