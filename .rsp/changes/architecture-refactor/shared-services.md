---
kind: refactor
summary: C · 合并模块、可见页面和规则的服务需求，消除无关权限变化引发的重复工作。
---

# Change: architecture-refactor/shared-services

## Proposal

让页面、模块和规则共享实际需要的系统服务。解决 Wi-Fi、蓝牙、供电和音频需求散落在多处，以及无关权限变化重启日历查询的问题。现有规则语义、系统接口和引擎协议是本阶段的边界。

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

从 [NativeModuleRegistry](../../../App/Application/NativeModuleRegistry.swift) 的使用者集合出发，将 [AppDelegate](../../../App/Application/AppDelegate.swift) 与 [AutomationController](../../../App/Automation/AutomationController.swift) 重复判断的条件归到一次可测试的需求计算。注册表应用差异，管理器继续持有具体监听和取消令牌。复用现有页面 UUID 管理局部会话。供电在电池模块工作时复用原生来源，其他时候由有需求的规则使用 HS2。

[CalendarManager](../../../App/Modules/Calendar/CalendarManager.swift) 区分启用、权限回读与事件库失效。设置和应用激活共享权限回读，用户主动授权、事件库变更、日期和筛选变化保留各自的刷新原因。

## Tasks

- [ ] 收拢规则与模块的需求计算，覆盖预览、USB 列表、设备电量等临时使用者，并核对原生供电和 HS2 切换。
- [ ] 接通服务启停与页面现有使用者，处理首份状态、停用回调、权限撤销、失败重试和退出。保留 Tools 拒绝停用的回写路径。
- [ ] 拆开日历权限检查与内容重载，合并激活、设置页和权限订阅触发的等价回读。核对授权恢复与提醒去重。
- [ ] 在现有注册表、日历和自动化测试中补齐缺失的调用计数与释放场景，更新涉及的契约和架构手册。

## Verify

### Required

- [ ] `NativeModuleRegistryTests`、`ModuleOwnershipTests`、`ToolsTests` 的 Core 用例验证重复协调、独立释放、拒绝停用与重试。用两个页面 ID 核对启动和停止次数。
- [ ] `CalendarConcurrencyTests`、`ModuleReliabilityTests` 与受控权限回读验证查询及取消次数、真实内容变更、撤权失效和提醒去重。
- [ ] `mise run test:automation` 验证包内 HS2、受控音量回读、隐藏网络身份、手动覆盖、锁屏暂停、重连和退出。用现有音量与锁屏规则验证共用条件、动作独立排序及未知条件阻止低优先级动作。
- [ ] 按需求切换核对供电规则每次只有一个有效来源。预览和 USB 列表按需使用引擎，草稿写入系统的次数为零，结束临时需求后按剩余使用者启停。

## Blockers

- requires `architecture-refactor/baseline`: 需要可重复的权限、查询和服务使用者对照，确认合并刷新后仍响应真实内容变化。
