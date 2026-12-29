---
kind: refactor
summary: C · 合并模块、可见页面和规则的服务需求，消除无关权限变化引发的重复工作。
---

# Change: architecture-refactor/shared-services

## Proposal

让页面、模块和规则共享实际需要的系统服务。统一 Wi-Fi、蓝牙、供电和音频的使用者判断，保留规则语义和引擎协议。日历权限回读与真实内容更新分别处理。

## Spec

### MODIFIED

- Requirement: 按[启停与共享契约](../../specs/design.md)合并需求。重复应用相同输入时新增启动、重复订阅和额外停止次数均为零。先连接消费者再启动来源，最后一位使用者离开时释放来源。
- Requirement: 按[自动化契约](../../specs/automation.md)区分系统输出、应用音量、网络身份、信号采样、蓝牙、电量和供电来源。权限变化只影响相关服务，内容变化按来源独立刷新。

### Acceptance

#### Scenario: 页面关闭后规则继续工作

- GIVEN 连接模块与音量 HUD 均关闭，仅启用按 Wi-Fi 调音量的规则，受控输出可读写且关闭离开时恢复
- WHEN 建立基线后离开并重新进入匹配网络，再把规则改成仅按 Wi-Fi 闲置锁屏，最后关闭规则
- THEN 重新进入时系统音量写入并回读一次。仅锁屏时保留 Wi-Fi 身份，释放音频。全程蓝牙、信号采样、应用音量会话均未启动，最后释放网络监听。

#### Scenario: 权限回读和内容变更各自生效

- GIVEN 已获授权的日历正在查询，用户停留在日历设置
- WHEN 切回应用、重复回读相同授权、改变蓝牙或位置权限，再依次触发事件库变化、撤权和重新授权
- THEN 前三类操作引起的日历取消和重发均为零。事件库变化刷新内容，撤权立即清理并丢弃迟到结果，恢复授权只重新加载一次。

#### Scenario: 多个窗口共用服务

- GIVEN 两个窗口同时展示音量详情，或展示已有授权及已连接设备的连接详情
- WHEN 移除一块屏幕，重复送达该窗口的退出事件，再关闭剩余窗口的详情
- THEN 共享工作只启动一次，移除首屏后继续，最后退出详情时停止相应的应用音量或设备电量工作。规则所需的服务独立存续。

## Design

[AutomationController](../../../App/Automation/AutomationController.swift) 从生效规则计算 [AutomationServiceDemand](../../../App/Automation/AutomationRule.swift)，先接通仍需的网络与输出观察，再由 [NativeModuleRegistry](../../../App/Application/NativeModuleRegistry.swift) 合并模块开关并应用差异。供电规则在电池模块运行时复用 IOPS。临时引擎需求由 `AutomationInputs` 汇总，音量扫描与设备电量分别沿用页面 UUID。

[CalendarManager](../../../App/Modules/Calendar/CalendarManager.swift) 区分启用、权限回读与事件库失效。设置和应用激活共享权限回读，用户主动授权、事件库变更、日期和筛选变化保留各自的刷新原因。

## Tasks

- [x] 合并规则的网络、音频与供电需求，按使用者复用监听。分开蓝牙与位置回读，保留预览、USB 及设备电量各自的作用域。
- [x] 接通首份状态、重新订阅、权限撤销与退出清理。两屏共享应用音量扫描，连接详情可见时按需获取电量。
- [x] 按日历当前有效访问权启停查询和提醒，等价回读保留在途任务，事件库变化重新读取目录。
- [x] 补齐原生注册表、日历并发与包内引擎的场景测试，更新模块与自动化契约和调用路径。

## Verify

### Required

- [x] `mise run test` 通过 460 项，按条件跳过 3 项。`NativeModuleRegistryTests`、`ModuleOwnershipTests`、`ToolsTests` 覆盖拒绝停用和重试。两个音量页面重复进入及退出，扫描任务数为 0 → 1 → 0。
- [x] `CalendarConcurrencyTests`、`ModuleReliabilityTests` 与权限测试通过。3 次等价回读保留首次 1 次目录、2 次事件查询，额外查询和取消为 0。事件库变更取消原 2 个请求，重新授权再加载一次，迟到数据未发布。日历和授权定向重复 3 轮共 15 次通过。
- [x] `mise run test:automation` 25 项通过。规则共享时网络与输出各订阅一次，隐藏身份、独立优先级、手动覆盖、暂停锁屏、重连均符合契约。关闭离开恢复后，受控网络重入只写入并回读一次 20%，切换成仅锁屏时只保留网络，停用后引擎退出。
- [x] 同次集成用例验证 HS2 → 原生 → HS2 的供电来源切换。USB 列表在退出预览后保持引擎，关闭列表后引擎停止，草稿写入 0 次。

### Conclusions

- 包内引擎使用受控网络、输出和注册表。真实外设授权、电量以及物理供电变化留给 Group 真机验收。

## Blockers

- requires `architecture-refactor/baseline`: 需要可重复的权限、查询和服务使用者对照，确认合并刷新后仍响应真实内容变化。
