# 发布准备与固定自签

准备发布时选定一个干净提交，在本地完成[核心测试与引擎集成](DEVELOPMENT.md#选择验证入口)，保留提交 SHA 与 `.xcresult`。桌面 UI 回归须单独显式安排。按涉及模块记录[真机验收](ACCEPTANCE.md)结果，未执行项标为待验证。若源码变化，重新验证受影响部分及发布前核心测试。

## 版本与身份

[Version.xcconfig](../Config/Version.xcconfig) 是版本、构建号、作者和版权的唯一来源。Xcode、关于页、产物名称和 Release CI 共用这些值。可通过 `mise exec -- python3 scripts/release.py metadata --arch arm64` 查看版本和文件名前缀。

主应用、Agent 桥接程序与内置引擎的标识分别为 `app.notchx`、`app.notchx.agent-bridge` 和 `app.notchx.automation`。版本变更保留这些身份及第三方版权。`Config/Signing/NotchX.cer` 只包含公钥证书。打包按证书精确指纹选择私钥并核对嵌套签名。

## 本地打包

使用 Apple Silicon 和[开发环境](DEVELOPMENT.md#环境与入口)中指定的工具链。`build` 需要已有的[本地签名材料](#本地签名材料)。每次使用新的结果目录。

```sh
git submodule update --init Vendor/Hammerspoon2
mise run test:automation
mise run test:full -- -resultBundlePath build/pre-release.xcresult
mise run build
mise run verify -- --arch arm64
```

最后一条命令单独复验 `build/arm64/NotchX.app`。应用包可用于权限升级验收。Xcode 普通 Run 与原生测试使用隔离开发构建，无需发布私钥。一般用户安装参见 [README](../README.md#发布说明)。

### 本地签名材料

项目使用已有固定证书。签名材料默认放在仓库外的 `~/.local/share/notchx/signing/`。

- `identity.p12` 与 `signing.password`：带私钥的签名身份及 P12 密码。
- `private-key.pem` 与 `private-key.password`：加密私钥及其密码，用于安全备份／恢复。
- `certificate.pem`：公钥证书副本。

私密目录权限为 700，私密文件权限为 600。请把目录作为敏感材料离线备份；不要提交、粘贴到聊天或上传到产物中。`.gitignore` 只是额外防线，不允许强制添加私钥。

`mise exec -- python3 scripts/release.py init-identity` **仅用于首次创建身份**，现有证书或目录存在时拒绝覆盖。其他机器和 CI 恢复同一份 P12，不重新生成。丢失私钥、证书轮换或以后切换 Developer ID 都需要重新验收授权保留。

凭据存放在其他位置时，用 `mise run build -- --identity-directory /安全的仓库外目录` 指定。

### 构建与产物复验

只打包 Release。在编译应用前核对证书与私钥，用同一身份签署一个最小探针并严格验签，探针只用于验签。自签证书无需加入系统信任，`find-identity -v` 的计数不足以判断实际签名能力。探针失败时立即停止。

主应用、桥接程序和固定修订的 Hammerspoon 2 按 arm64 编译。只在构建副本裁剪框架。签名顺序为 Sparkle、NotchXAutomation、媒体框架、Agent 桥接程序、主应用。包内每个 Mach-O 都必须只有 arm64。

构建子进程与签名 Secrets 隔离，成功或失败均清理临时钥匙串。仅在 GitHub Actions runner 上临时调整用户钥匙串搜索列表，结束时恢复。打包过程不安装和启动应用，不更改信任根、默认钥匙串、Gatekeeper 或下载隔离标记。

[打包脚本](../scripts/release.py) 在 `build/release/` 生成三个文件。

| 后缀 | 用途 |
| --- | --- |
| `.dmg` | 签名后的 arm64 应用和指向 `/Applications` 的链接 |
| `.dmg.sha256` | 对应镜像的校验和 |
| `.json` | 版本、作者、证书指纹、架构、HS2 修订、源码提交、工作区状态及公证状态 |

镜像创建后先校验，再以只读方式挂载并禁止自动打开窗口。脚本复核资源、许可、架构、版本和签名，验证完成或失败后均卸载。手动复验时使用实际文件名，例如 `mise run verify -- --arch arm64 --dmg build/release/NotchX-0.1.0-1-arm64.dmg`。

`hdiutil verify` 遇到 `Resource temporarily unavailable` 临时锁时，复用同一镜像，间隔 2 秒、5 秒重试，总计最多尝试 3 次，保留每次失败日志。超过上限、其他镜像错误、挂载、卸载或签名失败均终止流程。

## Release CI 与 Secrets

[Release 工作流](../.github/workflows/release.yml) 只允许 `oevery/notchx`。`ci-context` 在接触签名材料前核对事件和源码，后续任务使用预检锁定的提交。

| 触发方式 | 结果 |
| --- | --- |
| `main` 上的 `workflow_dispatch` | 快速检查、固定签名探针、arm64 打包及挂载验证。仅保存 CI 产物 |
| `release: published` | 正式版或预发布版发布后执行同样的检查，成功后由 `publish-assets` 向已有 Release 上传 DMG 和校验和 |

Release 页面先公开，附件在构建成功后出现。tag push、编辑说明与保存草稿均不触发构建。发布时工作流须已合入 `main`，标签须精确为 `v<版本号>`，与版本配置一致、指向事件提交且该提交属于 `origin/main` 历史。禁止额外版本后缀和移动标签。

### 运行器与缓存

CI 需要 Apple Silicon、macOS 27、Xcode 27 和 macOS 27 SDK 或更新版本。仓库变量 `NOTCHX_MACOS_RUNNER` 选择运行器，默认 `macos-latest`。`NOTCHX_DEVELOPER_DIR` 指定开发目录，默认 `/Applications/Xcode_27.3.app/Contents/Developer`。运行器需要实际具备所选工具链，快速检查会拒绝较旧的宿主、SDK 或工具链。

Actions 使用完整 SHA 固定版本。mise-action 使用 mise 2026.10.17，在 runner 临时目录 `notchx-tools` 中安装项目工具。工作流检出固定子模块，记录工具链版本，通过 `mise run check` 和 `mise run build -- --arch arm64` 复用本地入口。XCTest 和完整工具自测在本地单独运行。

编译缓存仅包含 `build/DerivedData-arm64/` 下的 `ModuleCache.noindex`、`SDKStatCaches.noindex` 和 `Build/Intermediates.noindex`。签名应用、`Build/Products`、发布产物和私钥材料均排除。缓存键包含 runner 系统与架构、macOS、Xcode 和 SDK 构建版本、目标架构及构建输入摘要。仅在相同工具链和目标架构前缀内回退，Xcode 决定实际重编译范围。成功运行后才保存缓存。

### 签名与上传权限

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

### 附件与重试

签名材料缺失、不完整或指纹不符时构建失败，禁止降级签名。预检与构建只需仓库读取权限。仅发布事件的上传任务获得 `contents: write`，并与签名私钥隔离。它读取构建 JSON，重新校验 DMG 的签名、架构、提交、来源记录和校验和。JSON 仅留在 CI 验证产物中。

CI 产物保留 14 天，DMG 直接下载，验证资料单独保存。上传目标固定为触发事件的 Release ID。上传任务保留既有 Release、tag 和旧附件。同名附件内容相同则跳过，内容不同或未上传完成时报错。上传中途失败可重跑该任务并复用原构建，重新构建引起的内容冲突需人工处理。

## 分发与权限限制

当前采用固定自签，未经 Apple 公证，首次打开可能被 Gatekeeper 拦截。当前构建未启用 Hardened Runtime。如改用 Developer ID 与公证，需要另行核对媒体框架加载、entitlements 以及 Hardened Runtime 兼容性。

固定证书和应用标识用于维持跨构建身份。用户需分别核对同包重启、覆盖升级后辅助功能、自动化、麦克风、语音识别和日历等授权的保留情况。验证时保留原权限和隔离状态。

未来正式签名公证需要：Apple Developer Program 资格、Team ID、Developer ID Application 证书及私钥/P12密码，以及公证用 App Store Connect API Key（Key ID、Issuer ID、私钥）或受支持的账户认证材料。这些放入专用 Secrets，不进 Git，本阶段不申请或使用。

参考依据：Apple《Code Signing Guide》的自签证书边界，以及 GitHub《Installing an Apple certificate on macOS runners》的临时钥匙串流程。

## Git 历史与交付边界

重建历史前必须在仓库外保存并验证可恢复备份，再建立只有当前已审查文件的新根提交。其他远端分支、标签、克隆及本地恢复引用可能仍保留旧历史；主线重建不等于旧对象被彻底清除，推送／替换远端历史需单独确认。提交、推送、CI 运行和发布分别授权，不因完成其中一步而自动执行其他步骤。

重建不能删除仍沿用代码的版权和必要来源，也不能靠清历史补救私钥泄露。来源说明保留在 [第三方说明](../THIRD_PARTY_NOTICES.md)与[许可证目录](../Licenses/)，不依赖旧提交号。发布构建应来自确定的干净提交，不能把本地验证包当成已发布版本。
