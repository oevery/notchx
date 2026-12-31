# NotchX 项目导航

**宿主**控制岛窗口、页面和焦点。**模块**提供内容与业务操作。**规则**在页面关闭后仍可使用所需的系统服务。**HS2** 指随包运行的 Hammerspoon 2 辅助进程。**Agent** 指通过本机 Magpie 查看模型活动、接收客户端事件的产品模块。

| 要处理的问题 | 当前约定 | 实现或操作入口 |
| --- | --- | --- |
| 安装、首次打开、启用功能 | [使用说明](README.md) | [第三方来源与许可](THIRD_PARTY_NOTICES.md) |
| 模块启停、岛上显示什么、窗口与焦点 | [宿主与模块](.rsp/specs/design.md) | [架构与调用路径](docs/ARCHITECTURE.md) |
| 播放状态、文件所有权、阅读恢复、工具和信息来源 | [原生模块](.rsp/specs/modules.md) | [各模块源码](App/Modules/) |
| Wi-Fi、时段、USB、供电、音量与锁屏 | [自动化](.rsp/specs/automation.md) | [引擎构建与验证](docs/DEVELOPMENT.md#内置自动化) |
| Magpie 网关、插件分发、权限提醒与原会话跳转 | [Agent 契约](.rsp/specs/agent.md) | [接入与排查](docs/AGENT.md) |
| 交互、偏好、控件与本地化 | [呈现与偏好](.rsp/specs/design.md#呈现与偏好) | [设置组件](docs/SETTINGS.md) · [拖动排序](docs/REORDERING.md) |
| 选择测试、构建、签名和交付 | [开发与验证](docs/DEVELOPMENT.md) | [真机清单](docs/ACCEPTANCE.md) · [发布](docs/RELEASE.md) |

[工程约定](AGENTS.md)说明操作权限和验证要求。[项目协作](docs/DEVELOPMENT.md#项目协作)说明如何查询 RSP 中的当前工作与契约。
