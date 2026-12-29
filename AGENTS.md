<!-- rsp:begin -->
## RSP Entry

RSP tracks current work, stable specs, and archives under `.rsp/`.

Use supplied or confirmed paths; discover only missing paths or applicable ancestor instructions, without overlapping whole-tree scans:
1. Nearest `AGENTS.md` for project or module instructions.
2. Root `CONTEXT.md` if present, then the relevant nearest `CONTEXT.md` for domain language, relationships, and navigation. If a legacy `CONTEXT-MAP.md` remains, retain its relevant context and use Core's context-migration branch; discovery alone does not authorize migration.
3. Establish the request's scope, authority and existing owner. A clear bounded request selecting one capability with sufficient owner facts loads that project Skill directly from `.agents/skills/`, without a Core or Focus preflight. For tracked work read the selected Change; for grouped work read its sibling Group Brief first. Read only relevant Specs and Decision Records under the configured authoritative path.
4. Load `rsp` at `.agents/skills/rsp/SKILL.md` for unresolved routing or ownership, actual cross-capability coordination, or lifecycle operations. Read `.rsp/focus.d/` only when needed to resolve or recover the owner; marker paths are open-work candidates and optional bounded Markdown is recovery guidance, not authority. An explicit WorkRef or the user's mentioned Change selects first; otherwise use current status and dependency evidence.

Direct capability invocation does not make tracked work untracked. Preserve existing Changes, required tracking prerequisites, Group dependencies, independent review and permission boundaries; missing prerequisites stop dependent work. Skills are the only workflow: hosts may discover them or read them directly, but a missing or unusable required Skill stops dependent work and must be reported as an incomplete installation. Do not use retired Rules or install implicitly.
Do not treat `.rsp/specs/` or `.rsp/changes/` as replacements for nearest `AGENTS.md` or `CONTEXT.md`.

This project pins RSP `4.3.0` in `.rsp/version`. For every CLI operation use `npx -y @oevery/rsp@4.3.0 <command>` (or a verified executable of that exact version). Skill examples use `rsp` as shorthand for this selected invocation. Never substitute `@latest`, a version range, or an unverified global CLI. Package fetching requires authority; if unavailable, report the gap. Only an authorized upgrade uses a deliberately selected target CLI with `update`; it updates the complete managed environment. Notices grant no upgrade authority.
<!-- rsp:end -->

# NotchX 工程约定

## 范围与记录

- 从 [CONTEXT.md](CONTEXT.md) 按任务查找契约和入口。局部、明确且能单独验证的改动可直接完成。有对应 Change 时沿用它，跨阶段交付、交接或待验收事项需要持续跟踪时再建 Change。
- 项目自有文档和 RSP 记录用简体中文，提交说明沿用英文 Conventional Commits。行为或边界改变时更新相关 Spec，操作步骤改变时更新对应指南。验证结果留在对应工作记录，手册只写当前用法和验收条件。
- 允许云端开发和按阶段直接交付到 `main`。提交、推送和触发 CI 分别按当前任务授权。禁止强推、创建标签或 Release、公开分发及操作所有者的 Mac。凭据、本地工具链及生成的构建产物留在仓库外或忽略目录。

## 实现约束

- 只支持 Apple Silicon（arm64）和 macOS 27 及以上。使用 Xcode 27 或更新版本、Swift 6 工具链，宿主用 Swift 5 语言模式，内置引擎沿用上游语言模式。宿主源码放在 `App/`，保持单一 Xcode 工程和一个用户可见的应用。禁止增加 macOS 27 之前的兼容分支。没有明确产品需求时，不恢复旧 SwiftPM／NotchKit 宿主、并行宿主或公共 SDK。
- 宿主统一管理呈现、焦点、尺寸、活动选择、生命周期、取消和权限协调。窗口管理、交互策略和内容渲染各有归属，复用已有状态与控制器，避免平行实现。优先使用原生 SwiftUI 控件和容器，窗口、焦点及永久侧栏使用公开 AppKit API。无明确需求时沿用系统背景、选择、尺寸与动画。
- 原生模块编译注册。宿主管理随包的 `NotchXAutomation.app`，仅运行受信任的内置脚本，禁止用户脚本和动态插件。页面与规则按需共享系统服务。启动时禁止自动申请新权限。
- Hammerspoon 2 使用固定修订的官方子模块，仅在构建副本替换入口与必要配置，保持上游工作树原样。上游遥测和更新端点保持停用。现有媒体适配和 HS2 已有的私有接口获准使用，新增私有接口须明确批准。升级时核查接口、资源、权限与许可，保留第三方来源和许可证原文，禁止复制受限许可代码。

## 验证与交付

- 优先使用 [mise 任务](mise.toml)。Swift 文件清单或测试分组变动后运行 `mise exec -- python3 scripts/generate-xcode-project.py` 并检查差异。详见[开发与验证](docs/DEVELOPMENT.md)。
- 用 `Tests/` 中的原生 XCTest 验证真实协作，覆盖生命周期、迟到结果、置顶与选择、停用等受影响行为。禁止裁剪源码拼装跨平台测试宿主。涉及应用包时在 macOS 上构建真实产物。
- 默认测试与 `--full` 的 XCTest 范围均为 Core。内置引擎集成单独使用 `mise run test:automation`。窗口、焦点与输入只在显式要求时运行 `mise run test:ui`（`--ui`）。真实刘海、透明度、权限、辅助功能与多屏效果留给[真机验收](docs/ACCEPTANCE.md)。
- CI 只接受 `main` 手动验证和 `release: published`。手动入口仅做预检、快速检查、签名打包和产物验证。CI 不运行 XCTest。只有发布事件在预检和 arm64 打包验证通过后向既有 Release 上传附件。详见[发布准备](docs/RELEASE.md)。
