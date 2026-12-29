# 发布准备与固定自签

## 版本与身份

`Config/Version.xcconfig` 是版本、构建号、作者和版权的唯一来源，当前为 **0.1.0（1）／oevery**。Xcode、关于页、包名和 Release CI 均读取这些值，不通过 CI 运行次数或 Git 提交数量推导版本。

应用标识仍为 `app.notchx`，Agent 桥接程序标识为 `app.notchx.agent-bridge`，内置引擎标识为 `app.notchx.automation`；不要为了版本重置修改这些身份。NotchX 的版权信息不替代第三方版权和许可。

`Config/Signing/NotchX.cer` 仅包含公钥证书。打包按该证书的精确指纹选择私钥，验证主应用、辅助程序和媒体框架的签名；证书同名但指纹不同不能通过。

## 本地打包

```sh
git submodule update --init Vendor/Hammerspoon2
mise run test:automation
mise run test:full -- -resultBundlePath build/pre-release.xcresult
mise run build
mise run verify -- --arch arm64
```

固定身份已在首次配置时创建，默认私密目录为 `~/.local/share/notchx/signing/`，不在仓库内：

- `identity.p12` 与 `signing.password`：带私钥的签名身份及 P12 密码。
- `private-key.pem` 与 `private-key.password`：加密私钥及其密码，用于安全备份／恢复。
- `certificate.pem`：公钥证书副本。

私密目录权限为 700，私密文件权限为 600。请把目录作为敏感材料离线备份；不要提交、粘贴到聊天或上传到产物中。`.gitignore` 只是额外防线，不允许强制添加私钥。

`python3 scripts/release.py init-identity` **仅用于首次创建身份**，现有证书或目录存在时拒绝覆盖。其他机器和 CI 恢复同一份 P12，不重新生成。丢失私钥、证书轮换或以后切换 Developer ID 都需要重新验收授权保留。

可用 `python3 scripts/release.py build --identity-directory /安全的仓库外目录` 指定凭据位置。`build` 生成 Apple Silicon 的 arm64 DMG。Xcode 普通 Run 和原生测试继续使用隔离的开发构建，不读取发布私钥；权限升级验收使用`build/arm64/NotchX.app`。

打包只支持 Release：编译前检查固定证书与私钥配对，再编译一个最小探针并使用相同身份签名、严格验签；探针不执行。自签证书不要求成为系统信任身份，不能仅用 `find-identity -v` 的数量判定是否可签名。探针失败立即停止，不进入应用构建。通过后按 arm64 编译应用、桥接程序与固定修订的 Hammerspoon 2，在构建副本中裁剪框架。依次签署 Sparkle、NotchXAutomation、媒体框架、Agent 桥接程序和主应用。每个 Mach-O 均须只有 arm64。

仅修改构建副本，不修改源目录中的第三方框架。构建子进程不继承签名 Secrets；临时钥匙串在成功和失败时均清理。仅在 GitHub Actions runner 上，将临时钥匙串临时加入用户搜索列表，并在结束时恢复原列表；本地不修改搜索列表。两端都不安装信任根、不修改默认钥匙串或 Gatekeeper、不移除隔离标记，不安装或启动应用。

产物位于 `build/release/`：`NotchX-0.1.0-1-arm64.dmg`（Apple Silicon），附 `.dmg.sha256` 与 `.json`。JSON 记录版本、作者、证书指纹、目标架构、Hammerspoon 2 修订、源码提交及脏工作区标记，明确标记未公证。DMG 包含应用与 `/Applications` 安装链接；创建后校验镜像、只读挂载且禁止自动打开窗口，再验证资源、许可证、架构、版本和签名，成功或验证失败均卸载。可用 `python3 scripts/release.py verify --arch arm64 --dmg build/release/NotchX-0.1.0-1-arm64.dmg` 复验。旧 Universal／ZIP 不再生成或上传；DMG 不改变自签、公证和 Gatekeeper 限制。

## Release CI 与 Secrets

镜像校验仅对 `hdiutil verify` 的 `Resource temporarily unavailable` 临时锁错误重试：最多 3 次，间隔 2、5 秒，复用同一镜像并保留每次失败日志。其他镜像错误、挂载／卸载及签名失败不重试或跳过，重试耗尽仍终止流程。

触发方式：main 分支的 `workflow_dispatch` 仅验证；`release: published` 在发布正式版或预发布版时打包并向该 Release 上传附件。不监听 tag push、Release 编辑或草稿保存，因此修改标题／说明不重建。Release 页面先公开，附件在构建成功后出现；失败时页面可能暂时没有附件。

发布前先将本工作流合入 main，再基于已验收提交创建 `v<版本号>` 的 Release。无密钥预检要求 tag 与 `Config/Version.xcconfig` 完全一致，指向事件提交且该提交属于 origin/main 历史；不接受版本后缀或移动 tag。所有后续任务使用预检锁定的提交。

CI 需要 Apple Silicon、macOS 27、Xcode 27 和 macOS 27 SDK 或更新版本。仓库变量 `NOTCHX_MACOS_RUNNER` 选择运行器，默认 `macos-latest`。`NOTCHX_DEVELOPER_DIR` 指定开发目录，默认 `/Applications/Xcode_27.3.app/Contents/Developer`。运行器需要实际具备所选工具链，快速检查会拒绝较旧的宿主、SDK 或工具链。

CI 的 mise-action 固定 SHA 与 mise 2026.10.17，只在临时 runner 中安装 `mise.toml` 声明的工具；通过 `mise run check` 和 `mise run build -- --arch arm64` 与本地共享入口。工具缓存仅包含临时 `notchx-tools` 目录，不含签名私钥；`check` 额外验证工作流语法与内嵌媒体来源哈希。

仅允许 `oevery/notchx`。预检通过后检出同一提交及其固定子模块，完成快速检查、签名探针、arm64 构建、签名及 DMG 挂载验证。仅发布事件在验证成功后上传。XCTest 和完整工具自测在本地单独执行。Actions 固定稳定版完整 SHA，日志记录实际工具链版本。

CI 编译缓存仅允许 `build/DerivedData-arm64/` 下的 `ModuleCache.noindex`、`SDKStatCaches.noindex` 和 `Build/Intermediates.noindex`，不缓存 `Build/Products`、签名应用、`build/release`、私钥目录或临时钥匙串。缓存键包含 runner 系统／架构、macOS build、Xcode build、SDK build、Release 目标架构和构建输入摘要；仅在相同工具链、相同目标架构前缀内回退恢复。恢复后仍由 Xcode 判断需要重编译的内容，不承诺与本地热增量完全相同。缓存仅在成功运行后保存，首次没有缓存属于正常情况。

测试由本地负责：发布前对准备触发 CI 的同一个干净提交运行不带筛选参数的 `--full`（Core 加工具自测），保留提交 SHA 与 `.xcresult`；若代码变化，重新验证受影响内容及发布前核心测试。窗口和焦点回归须另行显式运行 `--ui`，视觉和真实权限按人工验收清单执行，分别记录已验证／未验证。CI 不自动证明本地测试已通过，核心通过不等于 UI 或真机验收完成，打包成功也不是完整测试通过；首次构建耗时仍须独立观察。

仓库 **`release-signing` Environment** 只允许 `main` 分支与 `v*.*.*` tag，并在可用时启用人工审批。tag 通配符只是环境入口，版本格式及 main 归属由前置任务严格校验。该 Environment 配置两个 Secrets：

| Secret | 内容 |
| --- | --- |
| `NOTCHX_SIGNING_P12_BASE64` | 同一份 `identity.p12` 的 Base64 编码；Base64 不是加密 |
| `NOTCHX_SIGNING_P12_PASSWORD` | `signing.password` 的内容 |

无需 Apple 账户、Team ID、公证 API Key 或固定钥匙串密码；临时钥匙串密码每次随机生成。不要向普通测试、外部 PR 或其他工作流开放这些 Secrets。

以下命令由所有者在配置好 Environment 后手动运行，通过标准输入上传，不打印秘密：

```sh
base64 < "$HOME/.local/share/notchx/signing/identity.p12" | gh secret set NOTCHX_SIGNING_P12_BASE64 --repo oevery/notchx --env release-signing
gh secret set NOTCHX_SIGNING_P12_PASSWORD --repo oevery/notchx --env release-signing < "$HOME/.local/share/notchx/signing/signing.password"
```

CI 缺少 Secrets、凭据不完整或指纹不符都会失败，不降级为 ad-hoc 或无签名包。预检与构建仅有仓库读取权限；仅发布事件的上传任务获得 `contents: write`，且不接触签名私钥。它读取构建 JSON 并重新校验 DMG 的签名、架构、提交、来源记录和校验和，全部通过后只上传 arm64 DMG 及对应的 `.dmg.sha256`。JSON 继续保留在 CI 验证产物中，不作为 Release 附件。手动验证不会运行上传任务，也不自动清理已发布版本的旧附件。

CI 产物仍保留 14 天，每份 DMG 直接下载、不套 ZIP，验证资料单独保存。上传目标固定为触发事件的 Release ID，不创建或编辑 Release/tag。同名附件内容相同则跳过，不同或未上传完成则报错，不覆盖；上传途中失败可重跑失败的上传任务，复用同次构建产物。若重跑构建造成文件不同，须人工处理冲突。修改 Release 说明无需重跑 CI。

## 分发与权限限制

固定自签不是 Apple Developer ID，也未经过 Apple 公证，不能承诺默认 Gatekeeper 放行。当前自签流程不启用 Hardened Runtime；以后接入 Developer ID／公证时，需要另行核对媒体框架加载、entitlements 与 Hardened Runtime 兼容性，不能直接声称符合公证条件。

固定证书和应用标识提供跨构建身份，不等于所有隐私权限自动保留。用户需分别验证同包重启、不同构建升级后的辅助功能、自动化、麦克风、语音识别、日历等权限；不自动重置权限或清除隔离属性。

未来正式签名公证需要：Apple Developer Program 资格、Team ID、Developer ID Application 证书及私钥/P12密码，以及公证用 App Store Connect API Key（Key ID、Issuer ID、私钥）或受支持的账户认证材料。这些放入专用 Secrets，不进 Git，本阶段不申请或使用。

参考依据：Apple《Code Signing Guide》的自签证书边界，以及 GitHub《Installing an Apple certificate on macOS runners》的临时钥匙串流程。

## Git 历史与交付边界

重建历史前必须在仓库外保存并验证可恢复备份，再建立只有当前已审查文件的新根提交。其他远端分支、标签、克隆及本地恢复引用可能仍保留旧历史；主线重建不等于旧对象被彻底清除，推送／替换远端历史需单独确认。提交、推送、CI 运行和发布分别授权，不因完成其中一步而自动执行其他步骤。

重建不能删除仍沿用代码的版权和必要来源，也不能靠清历史补救私钥泄露。来源说明保留在 `THIRD_PARTY_NOTICES.md` 与 `Licenses/`，不依赖旧提交号。发布构建应来自确定的干净提交，不能把本地验证包当成已发布版本。
