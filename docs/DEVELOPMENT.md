# 开发与验证

## 环境与入口

1. 准备 Apple Silicon Mac、macOS 27、Xcode 27 和 macOS 27 SDK 或更新版本。宿主使用 Swift 6 工具链与 Swift 5 语言模式，内置引擎沿用上游设置。
2. 在仓库根目录执行 `git submodule update --init Vendor/Hammerspoon2`。工程入口为 `NotchX.xcodeproj` 的 `NotchX` scheme。首次构建会获取锁定的 Swift 包。
3. 审阅并信任项目的 [mise.toml](../mise.toml)。Python、actionlint 和 ShellCheck 的版本由该文件固定，已有版本可直接复用。缺少工具时由使用者执行 `mise install`。自动化可在单次进程内用 `MISE_TRUSTED_CONFIG_PATHS` 限定此仓库配置。Xcode、SDK、Perl、codesign 和 hdiutil 使用系统现有工具。

## 选择验证入口

| 目标 | 命令 | 范围 |
| --- | --- | --- |
| 检查工程、资源、本地化、版本和工作流 | `mise run check` | 与 CI 共享的快速检查，跳过编译与 XCTest |
| 日常行为 | `mise run test` | 工程和资源检查、版本读取、原生 Core |
| 发布前核心验证 | `mise run test:full` | Core 加工具自测，使用完整范围时省略测试筛选 |
| 只运行工具自测 | `mise run test:tools` | 工程检查器、发布脚本和本地化自测 |
| 媒体行为 | `mise run test:media` | 媒体协议、生命周期、状态与控制意图的 Core 子集 |
| 内置自动化 | `mise run test:automation` | 显式运行 AutomationTests，包含包内 HS2 进程与受控设备边界 |
| 桌面交互 | `mise run test:ui` | 仅显式运行 DesktopUI，会打开窗口、切换焦点和模拟输入 |
| 应用与 DMG | `mise run build` | 固定身份签名、arm64 打包及挂载复验，前提见[发布准备](RELEASE.md) |

日常和完整 Core 均跳过需要真实 HS2 子进程的用例。Core 和 DesktopUI 共享 `build/NativeTests` 缓存。给 Xcode 传递结果路径时，每次使用新的 `.xcresult` 名称。

```sh
# 定向 Core，跳过工具检查，仍校验计划边界
mise run test -- --native-only -only-testing:NotchXTests/AgentExperienceTests

# 完整 Core 与工具自测，保留结果
mise run test:full -- -resultBundlePath build/pre-release.xcresult

# 仅在明确安排桌面交互时选择以下入口
mise run test:ui -- -resultBundlePath build/desktop-ui.xcresult
mise run test:ui -- -only-testing:NotchXTests/CompactSlotLayoutTests NOTCHX_CAPTURE_TEST_IMAGES=1
```

Core、引擎集成、DesktopUI 和[人工验收](ACCEPTANCE.md)分别记录结果。真实刘海、动效、授权、升级保留及设备行为需要在目标设备核对。

## 项目协作

从[项目导航](../CONTEXT.md)进入相关契约和源码。RSP 是仓库协作工具，应用构建与测试独立使用上面的入口。需要使用 CLI 时准备 Node.js 22 或更新版本，按 [RSP Entry](../AGENTS.md#rsp-entry) 调用[固定版本](../.rsp/version)。下表中的 `rsp` 指该精确调用或已核实版本一致的可执行文件。

| 问题 | 查询 |
| --- | --- |
| 当前在做什么 | `rsp status`，再按工作名使用 `rsp show <work-ref>` |
| 哪份契约定义了某个行为 | `rsp specs` 或 `rsp specs --search 闲置锁屏`，按结果打开原文 |
| 工作记录结构和安装是否正常 | `rsp check` 和 `rsp doctor` |

## 测试维护

- [Groups.json](../TestPlans/Groups.json) 是分组来源。按用例是否涉及真实桌面分类。纯 Core 和纯 DesktopUI 以套件登记，混合套件只列 Core 方法，其余归 DesktopUI。生成器检查遗漏、重复和过期方法，生成互斥且覆盖完整的选择列表。
- 增删、移动 Swift 源文件或调整测试方法与分组后，运行 `mise exec -- python3 scripts/generate-xcode-project.py`，检查工程、共享 scheme 和测试计划差异。下一步运行 `mise run check` 检查同步。
- `-only-testing:` 和 `-skip-testing:` 只缩小当前组的范围。混合套件须指定组内方法。脚本拒绝跨组选择和覆盖 scheme、配置、计划或隔离标志。Core 的 Debug 测试宿主使用 `.prohibited` 并跳过普通引导。只有 DesktopUI 计划设置 `NOTCHX_DESKTOP_UI=1`。
- 在 `Tests/` 直接测试内部协作。只替换文件、时钟、权限、硬件和外部服务等边界。关注启停、过期结果、取消、选择、置顶及真实副作用。日历与语音夹具使用隔离服务，避免访问个人日历、麦克风或请求权限。
- 设置布局覆盖中英文和宽窄窗口。管理操作在各语言窄窗口中执行，宽窗口继续核对布局。等待页面、控件或状态变化，动画轨迹和真实超时才采样时间。错误推送用隔离 socket 的有序推送、ACK 与 EOF 验证，另测无推送超时。
- 布局断言默认执行。显式设置 `NOTCHX_CAPTURE_TEST_IMAGES=1` 后，CompactSlotLayoutTests 和 MusicLayoutTests 分别将 PNG 写入 `build/verification/compact-polish/` 和 `build/verification/music-layout/`，供人工查看。

| 受影响的行为 | 相关测试 |
| --- | --- |
| 服务共享、独立启停、拒绝停用与重试 | NativeModuleRegistryTests、ModuleOwnershipTests、ToolsTests |
| 活动选择、呈现与调度 | PresentationBehaviorTests、ModuleRefreshSchedulerTests、IslandMotionTests、AgentHostLifecycleTests |
| 旧偏好、主页、文件引用与阅读恢复 | PreferenceCompatibilityTests、SettingsRestoreTests |
| 规则优先级、双窗口音量详情、锁屏计时与引擎恢复 | AutomationTests |
| 暂存架导入、所有权、删除和导出 | ShelfTransferTests、ShelfRemovalTests、ShelfExportLifecycleTests |
| 智能体插件、桥接、网关和通知跳转 | AgentHookTransportTests、AgentExperienceTests、AgentHostLifecycleTests |
| 日历日期切换、撤权和提醒去重 | CalendarConcurrencyTests、ModuleReliabilityTests |
| 文稿与阅读恢复、音频释放和识别回调 | TeleprompterSessionTests、TeleprompterAudioLifecycleTests |

## 内置自动化

切换版本后同步子模块，核对 [Hammerspoon2.json](../Config/Hammerspoon2.json) 的固定修订。Xcode Run 和正式构建共用 [automation.py](../scripts/automation.py)，缓存位于 `build/Automation/`。只在构建副本中替换入口、加入共享通道、调整标识与 Info.plist，跳过上游文档和 SwiftLint 任务。按 `Package.resolved` 解析依赖，保留引擎、所需资源与 Sparkle 链接库，去掉上游 CLI、启动代理、脚本 XPC、默认配置和更新程序。

升级时核查入口、引擎设置、模块 API、私有接口、授权主体、依赖、许可和签名清单。若覆盖匹配数量、资源或身份漂移，先核实上游变动。[选型依据](../.rsp/specs/decisions/embedded-hammerspoon.md) · [规则与通信契约](../.rsp/specs/automation.md)

`mise run test:automation` 通过原生宿主启动包内辅助进程，验证规则快照、真实闲置时长读取、重连和退出。音量写入使用受控设备。锁屏动作在 JavaScriptCore 中运行随包脚本，以受控函数替代系统输入和实际锁屏。真实锁屏、音量与授权单独按[真机清单](ACCEPTANCE.md#自动化与系统能力)验收。

## MediaRemoteAdapter 更新

`Config/MediaRemoteAdapter.json` 固定上游 tag／commit、构建工具链、命令和当前入库文件 SHA-256；脚本与框架必须来自同一份源码。上游 plist 的 0.1.0 是框架内部版本，不是上游 release 版本。当前使用未打补丁的 v0.7.7，许可证保留上游原文。

更新时检出清单中的确定提交，用清单命令构建 `MediaRemoteAdapter` 目标（不运行上游测试播放器），保持框架符号链接并同步脚本、框架和校验值。CMake 只在维护第三方框架时需要，普通开发／CI 使用已入库框架；入库副本的 CMake、Xcode 和 SDK 版本记录在清单，不自动安装或切换本机工具链。不同工具链重建可能产生不同二进制哈希，清单用于验证入库副本，不承诺跨机器逐字节可复现。

`mise run check` 拒绝脚本、框架、许可证或清单不一致；`mise run test:media` 只选择媒体核心套件；`mise run build` 验证主应用、自动化引擎、桥接程序和框架的架构及固定签名。来源清单随应用复制到 `Contents/Resources/MediaRemoteAdapter/Provenance.json`。清单哈希针对原始双架构入库副本。发布时框架裁剪为 arm64 后重新签名，分发完整性以最终签名和 DMG 校验和为准。

继续使用 `stream --no-diff`，不自动启用无标题输出或实验性防抖。升级后播放、暂停、切歌、seek、封面、播放器切换与系统兼容性仍须人工验收；核心测试不能证明私有接口在真实播放器中可用。

## 脚本职责

| 入口 | 职责 |
| --- | --- |
| [generate-xcode-project.py](../scripts/generate-xcode-project.py) | 确定性生成应用工程、共享 scheme 和两份测试计划，保留个人工作区状态 |
| [check-native-project.py](../scripts/check-native-project.py) | 隔离生成后比对，检查宿主、测试隔离、系统版本、来源清单、文件哈希和框架链接 |
| [check-localization.py](../scripts/check-localization.py) | 校验本地化键、双语目录和格式参数 |
| [test.sh](../scripts/test.sh) | 默认 `--core`，兼容 `--daily`。`--full` 增加工具自测，`--ui` 选择桌面，`--checks-only` 只做静态检查，`--native-only` 定向 Core。先校验筛选，再调用 Xcode |
| [require-macos.sh](../scripts/require-macos.sh) | 测试与发布共用的系统、架构、Xcode 和 SDK 预检 |
| [build-native-components.sh](../scripts/build-native-components.sh) | Xcode 阶段重建资源和许可，组装内置引擎及已编译的 Agent 辅助程序 |
| [release.py](../scripts/release.py) | 读取版本，构建和验证签名应用、DMG 与 CI 交付输入 |
| [test-release.py](../scripts/test-release.py) | 自测环境预检、参数、失败传播、版本、架构、资源拒绝、P12 导出、私钥路径和权限、CI 缺失凭据及临时钥匙串清理 |
| [prepare-agent-icons.py](../scripts/prepare-agent-icons.py) | 更新 Magpie 时，从对应标签的本地源码生成 Hook 清单与内置 SVG，例如 `mise exec -- python3 scripts/prepare-agent-icons.py /path/to/magpie --version v0.1.8025`。核对清单、许可、图标与深浅色渲染后一起纳入版本控制。普通构建直接使用仓库资源。 |

## 产物与交付

`NotchXAgentBridge` 是 Xcode 构建的命令行依赖。Xcode 跟踪其源码、SDK、架构与编译选项，Debug 使用 `-Onone`，Release 使用 `-O`。正式包验证所有嵌套签名。

应用图标原图保存在 `Artwork/AppIcon.png`，运行时使用 `App/Resources/AppIcon.icns`。更新图标时从同一原图生成 16、32、128、256、512 点的 1×／2× PNG（最大 1024 像素），通过系统 `iconutil` 封装并反解核对；不要使用对照图或让模型分别重绘各尺寸。

构建和测试结果留在被忽略的 `build/`、`.build/`。应用位于 `build/arm64/NotchX.app`，DMG、校验和与来源记录位于 `build/release/`。本地打包止于构建和复验。固定签名、工作流触发条件和附件上传规则见[发布准备](RELEASE.md)。
