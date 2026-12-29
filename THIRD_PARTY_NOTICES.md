# 第三方来源与许可

感谢以下项目的原作者与贡献者，为 NotchX 提供代码、工具和设计启发。

## Maccy

用于模块拖动排序。来源：[p0deje/Maccy](https://github.com/p0deje/Maccy)。采用 MIT 许可证，版权 2025 Alex Rodionov；完整声明见 [Maccy-MIT.txt](Licenses/Maccy-MIT.txt)，随应用打包。

## MediaRemoteAdapter

用于系统媒体信息与播放控制。来源：[ungive/mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)。采用 BSD 3-Clause 许可证，完整声明见 [MediaRemoteAdapter-BSD-3-Clause.txt](Licenses/MediaRemoteAdapter-BSD-3-Clause.txt)，随应用打包。

脚本与框架统一来自 v0.7.7；固定源码、构建工具链及 SHA-256 见 [来源记录](Config/MediaRemoteAdapter.json)，该记录随应用打包。框架由未修改的上游源码构建，原始副本采用 ad-hoc 签名，分发副本由 NotchX 固定身份重签。适配器使用 macOS 私有媒体接口，未来系统兼容性无法保证。

## Hammerspoon 2

内置的 NotchXAutomation 使用 [Hammerspoon 2 2.0.1](https://github.com/Hammerspoon/Hammerspoon2/tree/735612665d76968805448ddffa914b76f1ae83e6)，遵循 [MIT 许可证](Vendor/Hammerspoon2/LICENSE)。修订与应用标识见 [来源记录](Config/Hammerspoon2.json)。构建时在临时副本替换应用入口，加入私有进程通道和 NotchX 规则脚本，移除独立应用的安装、更新与命令行组件。蓝牙电量使用上游已有的 IOBluetooth 私有接口，闲置锁屏使用上游 `hs.power.lockScreen()` 调用的 login.framework 私有接口。支持情况取决于系统和设备。

上游 Swift 依赖按其 `Package.resolved` 锁定。Hammerspoon 2、AXSwift、JavaScript-Core-Extras、Sparkle、swift-commandlinekit、swift-issue-reporting、swift-mqtt、xctest-dynamic-overlay 的许可证原文随辅助程序放在 `Contents/Resources/Licenses/`。构建清单随辅助程序存放于 `Contents/Resources/Hammerspoon2.json`。

## Agent 品牌标识

Codex 与 Claude Code 标识来自 [theSVG](https://thesvg.org)，仅用于识别对应应用，权利归各自所有者，不主张商标权或获得背书。资产来源见 [AgentBrandAssets.md](Licenses/AgentBrandAssets.md)。基础界面操作使用系统 SF Symbols。

## 设计参考

[CodeIsland](https://github.com/wxtsky/CodeIsland) 与 [Coucou](https://github.com/Louis-CFM/coucou) 为 Agent 会话发现和交互设计提供参考；未复制或打包其源码、声音或图像。

## 其他参考与来源

[SuperIsland](https://github.com/shobhit99/SuperIsland) 为早期设计参考及部分源码来源，保留原作者适用的版权与授权要求。

NotchX 应用图标的当前主图保存在 `Artwork/AppIcon.png`。文档精简、版权展示更新和 Git 历史重建均不改变第三方授权。
