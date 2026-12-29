---
kind: ops
summary: 为 NotchX 接入 RSP 4.3.0，建立项目导航和当前契约，整理用户与工程手册。
---

# Change: project-setup

## Proposal

为已有的 NotchX 工程接入 RSP，让维护者能从模块或问题直接找到当前约定、代码和验证入口。本次只整理协作文件和文档，应用、测试、构建与发布行为沿用现状。

## Spec

### ADDED

- Requirement: 项目使用固定版本的 RSP 和完整的七个核心 Skill。项目自有文档与工作记录用简体中文，提交说明沿用英文。
- Requirement: `README.md` 提供安装和运行入口。工程约定、当前契约、实现说明和真机验收各有明确归属，原有文档路径继续可用。

### Acceptance

#### Scenario: 维护者定位自动化行为

- GIVEN 需要确认关闭音量 HUD 后规则的行为
- WHEN 从 `CONTEXT.md` 或 `rsp specs` 查询自动化
- THEN 能找到服务共享条件、音量与锁屏各自的优先级、受控测试入口和真机验收范围。

#### Scenario: 维护者选择验证方式

- GIVEN 当前变更涉及模块生命周期或窗口焦点
- WHEN 从工程约定进入开发手册
- THEN 能区分默认 Core、显式自动化集成、显式桌面交互和人工检查，且能找到对应命令或清单。

## Design

沿用 RSP 标准安装和项目自有的 [工程约定](../../AGENTS.md)。根目录使用一份 [CONTEXT.md](../../CONTEXT.md) 做导航。[宿主契约](../specs/design.md)约定宿主与原生模块的分工，[模块](../specs/modules.md)、[自动化](../specs/automation.md)和 [Agent](../specs/agent.md) 各自维护业务细节。内置 HS2 的取舍见[引擎选型](../specs/decisions/embedded-hammerspoon.md)。保留 `docs/` 内的实现路径、用户操作、开发、发布和验收指南。架构审计里的候选设计留待具体任务决定。

## Tasks

- [x] 固定 RSP 4.3.0，安装核心套件并设置产物与提交语言。
- [x] 整理工程约定、根导航和现有手册，保留原文档入口。
- [x] 提取已实现的宿主、模块、自动化与 Agent 契约，与实现核对。

## Verify

### Required

- [x] `rsp doctor`、`rsp skills list` 和 `rsp config --json` 确认固定版本与七个核心 Skill 一致，产物为 `zh-CN`、提交为 `en`，工作流为 `off/ask`。
- [x] `rsp status`、`rsp check` 和 `rsp specs --json` 识别 `project-setup`、四份 Spec 和一份决策记录，结构检查通过。
- [x] 项目 Markdown 本地链接与标题锚点有效。沿自动化和测试导航核对了服务使用者、动作优先级、测试分组与真实设备边界。
- [x] `mise run check`、`git diff --check` 和新增文件检查通过，改动限于 RSP 与文档。

## Blockers

None
