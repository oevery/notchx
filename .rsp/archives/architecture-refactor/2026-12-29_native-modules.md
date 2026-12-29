---
kind: refactor
summary: D · 理清 11 个原生模块的数据、操作、取消和呈现边界。
---

# Change: architecture-refactor/native-modules

## Proposal

让全部 11 个原生模块通过一致的宿主边界工作。模块处理业务数据、动作结果和取消，宿主处理跨模块呈现与服务共享。优先拆开音乐、通知、暂存架和提词器中生命周期不同的工作。已有清晰边界的模块以核对和回归为主。

## Spec

### MODIFIED

- Requirement: 依据[原生模块契约](../../specs/modules.md)，模块向宿主提供展示事实或操作意图，宿主决定打开、保持、交接和返回。模块级数据采集与页面可见期工作各自按需运行。
- Requirement: 操作结果绑定来源、会话或文件身份。停用时撤销可取消工作，已经执行的副作用按真实结果收尾。[Agent 原会话](../../specs/agent.md)的写入确认和[自动化](../../specs/automation.md)的动作裁决各自独立。

### Acceptance

#### Scenario: 切换来源时旧结果失效

- GIVEN 播放器封面或控制回读在途，另有通知正在补全内容
- WHEN 切换播放器并清除该通知，随后旧请求返回
- THEN 只展示当前曲目及其控制状态，已清除通知保持清除，用户正在浏览的页面保持选中。

#### Scenario: 退出页面时保护用户数据

- GIVEN 暂存架含原文件引用与受管副本，提词器有草稿和已保存的阅读位置
- WHEN 在删除撤销期停用暂存架，再停用并恢复提词器
- THEN 引用原件仍在原路径且内容完整，撤销期条目恢复。草稿与生效文稿各自保留，阅读恢复在原文稿的有效位置并保持暂停，麦克风处于释放状态。

#### Scenario: 多个模块请求呈现

- GIVEN 用户正在编辑 Agent 草稿或操作暂存架浮层
- WHEN 出现审批或日历提醒，用户结束操作、切页并收到旧窗口的完成回调
- THEN 编辑或操作期间页面保持选中，待处理内容按原规则可达，旧请求只能释放自己的保持。

## Design

沿编译期目录和现有原生管理器定位生命周期冲突。音乐、通知、暂存架和提词器拆出下列工作。其余七项沿用原管理器与 B、C 阶段的宿主入口。

| 模块 | 业务归属与交接点 |
| --- | --- |
| 音乐 | `MediaRemoteStream` 以一次读取循环持有进程、管道和退避，沿用原分帧、协议和命令执行器。`NowPlayingManager` 按来源确认回读，脚本快照与封面各自收口到 `NowPlayingScriptSource` 和 `PlaybackArtworkLoader`。 |
| 通知 | `NotificationSources` 持有系统回调、调度令牌和按事件取消的补全，`WhatsAppBannerReader` 解析横幅。`NotificationManager` 过滤、去重、暂停、清除并请求宿主提示或交接。 |
| 暂存架 | `ShelfStore` 保留条目和删除事务。导入文件归 `ShelfDropSession`，副本与租约归 `ShelfExportSession`，文件面板、共享与 Quick Look 由 `ShelfPresentation` 持有交接。 |
| 提词器 | `TeleprompterSessionStore` 管草稿与检查点。播放会话管倒计时和识别，快捷键跟随模块启停。`AppState.presentTeleprompter` 处理恢复、播放与释放。 |
| Agent | `AgentManager` 按原会话和请求身份保留草稿及审批。通道回执以当次请求为准，宿主按 `attentionRequestID` 感知新请求。 |
| 工具 | `ToolsManager` 持有系统断言、按键拦截和释放失败重试。清洁中断结束本次会话，宿主处理工具页导航与锁屏暂停。 |
| 日历 | `CalendarManager` 按访问权和日期管理来源、在途查询和提醒，复用 C 的权限回读及撤权取消。 |
| 天气 | 从 `ModuleType.definition` 追到 `WeatherSettingsDetail`、`HomeWeatherPanel` 和展开视图，复用 `weatherPreferences`、`WeatherManager` 与宿主调度。切换地点废弃旧请求。 |
| 电池 | 区分供电事实、有效样本、历史与阈值事件。规则复用供电事实。 |
| 连接 | 按 C 的授权及使用者区分 Wi-Fi 身份、可见信号、蓝牙连接和设备电量，详情退出释放扫描需求。 |
| 音量 | 系统输出读写与设备回读共用一个来源，`MediaAppVolumeManager` 以可见页面身份持有应用音量扫描。 |

## Tasks

- [x] 将流重连、脚本快照和封面操作移出播放器状态管理，合并播放与切歌命令及原来源的取消入口。
- [x] 按通知来源管理采集与补全，保留列表的暂停、去重、过滤和清除记录。
- [x] 收拢暂存架导入、导出与面板交接，保护混合批次已就绪文件与原件。沿用删除事务和租约。
- [x] 提词器向宿主请求恢复、播放和释放，保留本地倒计时、音频、草稿与检查点。
- [x] 核对其余七项的注册、启停和展示输入，沿用现有服务、原会话与模块边界。
- [x] 补齐媒体、通知和暂存架回归，重新生成并检查工程与测试分组，更新原生模块契约和架构手册。

## Verify

### Required

- [x] `mise run test:media` 40 项通过。覆盖分帧、暂停保留、进度跳转、模式确认和旧封面失效。短命子进程写完立即退出，连续收到两次末帧，仅发生一次重连，主动停止后断开次数维持 1。
- [x] `ShelfTransferTests`、`ShelfRemovalTests`、`ShelfExportLifecycleTests` 覆盖原件、置顶、撤销、失败重试和租约。批量共享第二项失败时，首项仍完成导出拷贝。切页后清除临时文件、释放保持。提词器会话及音频测试确认草稿与检查点独立、恢复暂停、资源单次释放、迟到识别失效。
- [x] `mise run test` 463 项通过，3 项按条件跳过。通知清除后头像与预览均未恢复。日历撤权、天气旧请求、电池基线、编辑时审批排队、旧交接释放、未知写入保留草稿且自动重发 0 次、工具释放失败与清洁中断均通过。流重连、封面、清除和批量导出定向重复 3 轮共 12 次通过。
- [x] 核对设计表 11 项。天气的目录、设置、主页与详情共用原管理器、单位偏好、调度与导航。`mise run test:automation` 25 项通过，涵盖网络和输出共享以及包内引擎。`mise run check` 通过，工程新增 7 个宿主源，Core 新增 3 项。

### Conclusions

- 实测使用受控播放器进程、文件提供者和系统服务输入。真实媒体应用、横幅授权、音频设备与系统分享窗口归 Group 真机验收。

## Blockers

- requires `architecture-refactor/host-state`: 模块交出页面选择和保持控制前，需要统一的呈现入口处理请求与释放。
- requires `architecture-refactor/shared-services`: 模块交出重复监听前，需要可按使用者接管和释放的系统服务。
