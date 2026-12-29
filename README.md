# NotchX

基于 SwiftUI 和 AppKit 的原生 macOS 灵动岛应用，将音乐、设备状态、暂存架、日历、提词器和 Agent 会话集中展示在屏幕顶部。

## 运行

仅支持 Apple Silicon 和 macOS 27 及以上。源码构建使用 Xcode 27 或更新版本。

1. 首次检出执行 `git submodule update --init Vendor/Hammerspoon2`。用 Xcode 打开 `NotchX.xcodeproj`，选择 `NotchX` scheme 和 `My Mac` 后运行。
2. 在设置的模块管理中按需启用功能；主页布局独立配置。
3. 在相关模块设置中手动授予所需权限。关闭模块会停止该页面的工作，保留设置和用户内容。独立启用的规则可继续使用共享系统能力。

用户只需安装 NotchX。构建时从固定修订组装内置 Hammerspoon 2，首次构建需要获取锁定的 Swift 包。自动化只运行随包脚本，上游遥测、更新和脚本导入入口已停用。天气和主动启用的集成仍可能使用网络。

当前版本从 **0.1.0（1）** 开始，由 **oevery** 维护；版本与版权统一配置在 `Config/Version.xcconfig`。Xcode 普通运行默认使用临时签名，重新构建后可能需要重新授权。本地打包与 Release CI 使用同一张固定自签证书，不需要 Apple 开发者账户；私钥只保存在仓库外或 CI Secrets。详见 [发布准备与签名](docs/RELEASE.md)。

## 功能与边界

- **音乐**：媒体信息、播放控制、进度与播放器导航。悬停或点击紧凑音乐区、点击主页音乐标题可打开播放页；展开后的封面打开播放器。进度和播放模式以播放器反馈为准，未知状态不冒充成功。网易云收藏依赖明确授予的辅助功能权限与可识别的中文菜单。
- **自动化**：在设置中启用自动化并添加音量规则。可组合 Wi-Fi、跨午夜的时间段、USB 设备和供电方式，指定输出设备和目标音量。规则按列表顺序匹配，启动或保存时先同步当前状态。需要立即执行可点按“立即应用”。手动改动优先，退出场景时可选择恢复仍未改变的音量。规则仅在 NotchX 运行期间生效。
- **设备与信息**：音量、电池、连接状态、日历、天气和通知；可用性取决于硬件、权限和数据源。
- **暂存架**：暂存、搜索、复制、拖放与共享。普通文件作为引用；临时文件和文件承诺转为受管副本。删除引用不删除原文件，受管文件删除失败可重试；用户删除提供十秒撤销。
- **提词器**：文稿编辑、独立草稿、阅读进度恢复与可选语音跟读。恢复阅读不会自动开始录音或请求权限。
- **工具**：保持唤醒与键盘清洁。保持唤醒不阻止合盖或主动睡眠；键盘清洁需辅助功能权限，通过鼠标点击“结束清洁”退出，没有超时或键盘退出快捷键。电源键、Touch ID 和硬件媒体键需真机确认。
- **Agent**：默认关闭，连接已有 Codex Desktop 或 CLI daemon 的原会话，展示活动、计划、子代理、问题和受支持审批。运行中默认“引导”，可“排队”，结束后可“发送”；能力不可用时禁用操作，结果不确定时保留草稿、不自动重发。Hooks 是默认关闭的可选后备，不会因启用 Agent 自动安装或获信任。详见 [Agent 接入](docs/AGENT.md)。

媒体控制和部分蓝牙设备电量依赖系统私有接口，可用性受系统版本、播放器、设备与实际授权影响。连接页只在可见且两端已经获得蓝牙权限时查询设备电量。

## 发布说明

下载适用于 macOS 27+ 的 arm64 镜像。打开 DMG，将应用拖入 Applications。固定自签、未经 Apple 公证，首次打开可能被系统拦截；权限按需授予。

下载 arm64 DMG 和同名 `.sha256` 到同一目录，可用 `shasum -a 256 -c <文件名>.dmg.sha256` 校验。

### 首次打开受阻

当前发布产物使用固定自签证书，未经 Apple 公证，首次打开可能被 macOS 拦截。如果出现“已损坏，无法打开”等提示，不应直接认定为误报：文件损坏或签名异常也需要排查。

1. 确认 DMG 和同名 `.sha256` 均来自本项目的 Release，并按上面的命令校验；校验失败时停止安装，重新从可信来源下载，不执行下面的命令。校验和只能核对文件是否与发布文件一致，不等于安全认证。
2. 打开 DMG，将 `NotchX.app` 拖入 `/Applications`（应用程序），不要直接从 DMG 中运行。
3. 仅在确认来源可信、校验通过并接受运行未经 Apple 公证应用的风险后，打开终端，执行以下命令，移除已安装 NotchX 的下载隔离标记：

   ```sh
   xattr -rd com.apple.quarantine "/Applications/NotchX.app"
   ```

4. 再次从“应用程序”打开 NotchX。若仍无法打开，停止尝试绕过，保留错误提示并进一步检查下载文件和应用签名。

此命令仅针对指定的 NotchX 应用包及其内部文件移除 `com.apple.quarantine`，不会修复损坏文件或签名，也不代表应用已通过 Apple 安全认证。不要扩大命令的目标目录、清除所有扩展属性或关闭全局 Gatekeeper；若系统明确提示恶意软件，不使用此步骤绕过。

## 开发与验证

仓库内 `mise.toml` 固定 Python、actionlint 和 ShellCheck，并提供本地／CI 共用入口。先审阅并信任该项目配置；缺少工具时由使用者执行 `mise install`，不运行 `mise use -g` 或更改全局 Xcode。

```sh
# 日常核心行为测试：不操作桌面 UI
mise run test

# 发布前核心测试及工具自测：仍不运行桌面 UI
mise run test:full -- -resultBundlePath build/pre-release.xcresult

# 显式桌面 UI 回归：会打开窗口、切换焦点，请单独安排
mise run test:ui -- -resultBundlePath build/desktop-ui.xcresult

# 使用原生测试宿主验证内置引擎与自动化，不改系统音量
mise run test:automation

# 构建 arm64 DMG，校验辅助程序、资源与签名
mise run build
```

应用位于 `build/arm64/NotchX.app`，带版本号与架构的 DMG、校验和及构建说明位于 `build/release/`。这些是固定自签、未经 Apple 公证的产物，不保证默认 Gatekeeper 放行或升级时所有权限自动保留。构建脚本不会安装或启动应用，不会修改系统信任与安全设置。

增加或删除原生 Swift 文件后，运行 `python3 scripts/generate-xcode-project.py` 并检查工程差异。测试分组在 `TestPlans/Groups.json` 维护；默认 Core，DesktopUI 仅显式运行。CI 支持手动验证及 Release 发布触发，不运行 XCTest；仅发布事件在 arm64 验证成功后上传附件，修改发布说明不重建。发布前分别确认同一提交的核心自动测试、涉及的 UI 回归和人工验收；核心通过不代表桌面 UI 已验证。详见 [开发与验证](docs/DEVELOPMENT.md) 和 [验收清单](docs/ACCEPTANCE.md)。

## 目录与文档

- `App/`：唯一应用目标，包含宿主、原生模块、设置、本地化与资源。
- `Automation/`：自动化进程入口和随包规则脚本，上游固定于 `Vendor/Hammerspoon2`。
- `Helpers/`：随应用构建的 Agent 桥接程序。
- `Tests/`：原生应用测试。
- `scripts/`：工程生成、检查、资源处理与打包。
- [架构与所有权](docs/ARCHITECTURE.md)
- [设置组件约定](docs/SETTINGS.md)
- [排序组件](docs/REORDERING.md)
- [第三方来源与许可](THIRD_PARTY_NOTICES.md)
- [发布准备与签名](docs/RELEASE.md)

项目自有文档仅维护中文；界面仍支持系统语言、简体中文和英文。第三方许可证保留原文。当前主线不包含旧 SwiftPM 宿主或 SDK，不另行维护开发流水；必要来源记录保留在当前许可文件中，不依赖旧 Git 历史。
