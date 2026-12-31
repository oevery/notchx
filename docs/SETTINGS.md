# 设置组件约定

新增设置时，先确定值由哪个模块持有、使用哪个偏好域，再按下表选组件。通用控件只负责呈现和回调。页面负责范围、读写、授权、设备操作与恢复事务。[呈现与偏好](../.rsp/specs/design.md#呈现与偏好)

## 刘海外观与公共视图

岛使用烟黑磨砂外观。紧凑态为不透明黑色。展开后由宿主绘制窗口后方磨砂，切页沿用同一材质。减少透明度或增强对比度时使用不透明黑色，增强对比度时同时提高文字和边线对比。旧 `appearance.theme` 键停止读写，其他偏好照常保留。独立设置窗口遵循系统外观。

[IslandDesign.swift](../App/Views/Shared/IslandDesign.swift) 提供岛内公共组件。`IslandPalette` 管理文字和状态色，`IslandTypography` 管理标题、辅助信息与元数据，`IslandButtonStyle` 提供导航、图标、行和主次操作的反馈。空状态和分组标题复用 `IslandEmptyState`、`IslandSectionHeading`。辅助文字用不透明语义色，天气、事件来源和需要关注的状态保留必要着色。

二级界面按呈现位置取外观。暂存架导入结果和提词器阅读设置等原生浮层随岛深色。`IslandMenuButton` 为全部模块、岛内时长、待处理事件、音频设备、通知暂停、提词跳段和暂存架清理菜单指定岛内外观，AppKit 处理当前项、键盘导航与取消。系统文件选择和 Quick Look 沿用原生外观。

### 基础控件尺寸

- `BasicControlSize` 提供 `regular`（默认）与 `small`（紧凑组）。组内继承相同尺寸，主次操作只换外观。岛内基础按钮、下拉触发器和文本框使用 32／24 pt 最小边框高度以及配套字号和内边距，宽度随内容或输入范围变化，保持焦点环完整。
- 普通和紧凑控件分别使用 9／7 pt 连续圆角。顶栏入口统一为 36 × 32 pt。图标菜单使用 `IslandIconMenu`，与同档按钮共用悬停底色、选中填充和描边。主页标题、日历日期和天气预警入口使用 `IslandDisclosureButton`，文字与右箭头两侧各留 7 pt。
- 天气分段使用 `IslandSegmentedPicker`，由原生选择器处理键盘和焦点。模块提供当前可用选项和选中值，切换后正文回到顶部。
- 保持唤醒标题独占一行，下一行的时长、分钟数与主操作同高。紧凑组用于暂存架工具栏与结果、Agent 活动与用量、音频输出、通知管理、日历、天气、连接和提词器工具栏。
- 设置表单使用对应档位的原生按钮、选择器和文本框。`DisclosureTrigger` 共享展开行为，设置标题使用原生主前景与禁用反馈，说明使用次要前景。
- 开关、滑轨、步进器和进度指示器保留原生形状。紧凑槽位、导航与播放图标、文件卡片保留各自的命中区。系统菜单行、编辑窗口和面板使用原生边框。

岛内按钮在边框内绘制焦点提示。纯文本输入框将已有的焦点状态传给 `islandInputChrome(focused:)`，原生菜单和数值输入沿用系统焦点。提示需要用户处理时，`IslandStatusLabel` 可同时显示图标和原因。

动效由 `IslandMotion` 和宿主控制。展开采用平滑弹性，收起避免回弹，切页短距离缩放淡入，按钮提供轻微按压和悬停反馈。减少动态效果或启用省电策略时，岛体直接采用目标尺寸，页面保留短淡入。

### 岛内页面高度

[IslandLayout](../App/Application/IslandLayout.swift) 的 `pageSize` 已扣除缺口、工具栏和内边距。[ModuleContent](../App/Views/ModuleContent.swift) 为普通内容提供 [IslandReadingArea](../App/Views/Shared/IslandPageLayout.swift)，按最终宽度测量正文。已有列表、网格或阅读视口的页面由模块安排滚动，避免在同一方向再套滚动层。

需要固定操作时，参考[音量页](../App/Modules/SystemHUD/SystemHUDExpandedView.swift)使用 `IslandReadingPage`。将操作及相邻留白放入 `controls`，正文放入 `content`。顶栏参考 [Agent](../App/Modules/Agent/AgentPanelViews.swift)，底栏使用 `controlsAtBottom: true`。需要整体显示的输入和按钮放在同一行，在外层留白之前用 `islandControlRow(focused:)` 标记，传入当前窗口的编辑焦点。短正文按实际高度留位，空正文让出空间。操作区自身超高时可独立滚动，两区无法同时显示时共用一个滚动区。页面目标尺寸直接生效，局部控件沿用各自的动画。

### 保持唤醒的行内编辑

岛内时长在分钟数位置编辑，保持操作行高度。数值输入和步进只更新草稿。「完成」或回车确认 1～1440 分钟并选择自定义时长，启动仍由主操作控制。Esc 或「取消」丢弃草稿，两种退出方式都归还焦点。切页、停用或设置端更新会丢弃岛内草稿。设置页继续使用原生表单。

## 设置窗口组件

公共实现见 [SettingsComponents.swift](../App/Settings/SettingsComponents.swift)。行布局、字号、选择器宽度和内边距由公共组件统一管理。

| 场景 | 使用组件 |
| --- | --- |
| 页头 | SettingPageHeader，可选 trailing 放置模块总开关 |
| 分组与说明 | SettingGroup、SettingSectionLabel；无内边距的 SettingSupportingText 与分组内的 SettingNote |
| 开关 | 普通设置用 SettingToggleRow；页头、模块列表与复合行用 SettingSwitch |
| 权限状态 | SettingPermissionRow，页面提供授权状态、状态文案和操作 |
| 枚举选择 | SettingPickerRow，只有互斥的短选项使用 segmented |
| 精确数值、日历提前提醒、倒计时 | SettingNumberRow，提供范围、步长与单位 |
| 体感类时长 | SettingSliderNumberRow，range 保留输入范围，可选 commonRange 指定滑块常用范围，不叠加步进器 |
| 其他滑块 | SettingSliderRow 用于滑块与只读数值；连续尺寸复用 SettingSliderNumberRow |
| 按钮操作 | SettingActionRow；复合行用 SettingRow，多项纵向操作用 SettingActions |
| 恢复与撤销 | SettingRestoreRow，由页面提供已有事务回调 |
| 折叠内容 | SettingDisclosureGroup，子行不再叠加水平内边距 |
| 搜索与多行信息 | SettingContent、SettingSearchField |

### 导航与定位

通用依次放置基本、显示、交互、能耗和权限。主页布局与外观各自独立。功能组包含模块管理与自动化，模块详情沿用用户顺序。高级页分别提供自动化和能耗诊断。

指定跳转由 [SettingsNavigation](../App/Settings/SettingsWindowController.swift) 选择页面并发出一次定位请求，目标视图使用 `settingsDestination` 标记。普通打开只复用窗口。模块开关表达启用意愿，权限提示只说明受影响的能力。已启用的关联规则按身份跳转。

[自动化编辑器](../App/Settings/AutomationEditor.swift) 的预览、取消与保存留在固定操作区。各动作独立展开，切换时保留本次输入，保存时只提交已选动作。错误摘要定位第一处需要完善的字段。状态、优先级与动作回执遵循[自动化契约](../.rsp/specs/automation.md)。

### 布局与权限

- 页头使用 `SettingPageHeader` 的 `trailing` 插槽放置总开关，标题和开关分别对齐卡片外缘。卡片内按内容边缘对齐。窄窗口把右栏控件移到标题下方，保留同一个实例和输入状态。
- `SettingSwitch` 使用原生常规尺寸与开关样式，隐藏视觉标签，保留可访问名称。调用方传入原有绑定和标识，模块开关与具体选项独立。
- 共享权限用 `SharedPermissionRow` 读取宿主快照，按可用信息显示检查中、等待确认、请求访问、打开系统设置或受限。蓝牙电量另行核对辅助进程授权。
- `SettingPermissionRow` 用绿色勾选表示已授权或就绪。单按钮与多按钮共用 `SettingActions` 的右对齐和间距。页面根据授权结果决定文案和操作。通知页只管理应用内提醒的样式、投递、隐私和历史。单纯渲染控件不能触发权限请求。

### 文案与本地化

- 标题使用系统主前景。`SettingTypography.supporting` 采用原生 `.callout`（12 pt）。行说明、恢复范围、兼容性说明、权限解释、诊断及搜索错误共用辅助字号。普通辅助文案用 `SettingSupportingText`，需要卡片内边距时用 `SettingNote`，保留自动换行、动态日期和错误状态语义色。
- 内置文案使用稳定的本地化键。日历名、账户来源和已格式化的外部文本按原文显示。`SettingRow`、`SettingSwitch` 传 `localizesTitle: false`，`SettingNote` 传 `localizesText: false`，`SettingSupportingText` 使用 `verbatim`。可访问名称遵循相同规则。
- 暂存架的 Keep forever 表示「永久保留」，置顶只表示免于自动清理。区分 NotchX 的 Energy saver「省电模式」和 macOS 的 Low Power Mode「低电量模式」。区分保留时间、提醒展示时长与收起延迟。中文统一使用「主页」「文稿」「自动提示」。

### 数值输入与恢复

时长单位单独显示并本地化。悬停、收起和事件展示时长使用连续滑块与可编辑数值共用一个值，避免离散刻度吸附已有精确值。日历提前分钟数与倒计时使用数值加原生有界步进器。尺寸和列宽保留原输入范围。

| 时长（秒） | 滑块常用范围 | 完整输入范围 |
| --- | --- | --- |
| 音量、电源状态、充满、设备连接与断开 | 1～5 | 1～30 |
| 低电量、通知 | 1～10 | 1～30 |
| 日历提醒 | 1～15 | 1～30 |
| 展开收起延迟 | 0.1～3 | 0.1～10 |
| 悬停延迟 | 0～1 | 0～1.5 |

- 超出常用范围的旧值或新提交值会扩展滑块尺度。本次显示期间只扩展，重新打开页面时按常用范围与当前值重算。临时尺度只保留在界面内。
- [SettingNumericTextField](../App/Settings/SettingNumericTextField.swift) 使用原生 `NSTextField` 和单元格自有的 `NSTextView`。只在该数值编辑器关闭文本检查与自动补全。窗口共享编辑器、系统偏好和性能检查器保持原设置。
- `SettingNumberField` 在回车或失焦时提交草稿，非法输入回到当前有效值，越界时限制到完整输入范围。`Binding.settingInteger` 提交时取最近整数。浏览、缩放和格式化不得写回或舍入存储值。
- 默认值是恢复目标。恢复或撤销前更新 `resetGeneration`，模块通过 `settingResetGeneration` 环境值传递。滑块操作、外部值变化和恢复代次都会废弃旧草稿，避免迟到的失焦回调覆盖新状态。[恢复事务](../App/Settings/SettingsRestore.swift)

## 验证

`SettingsControlsTests`、`SettingsRestoreTests` 和 `SettingsOrganizationTests` 中的 Core 方法覆盖数值、偏好和恢复。真实控件及双语言、双宽度矩阵在显式 DesktopUI 中由 `SettingsLayoutTests` 和 `SettingsOrganizationTests` 的界面方法覆盖。[测试入口](DEVELOPMENT.md#选择验证入口) · [真机验收](ACCEPTANCE.md#宿主设置与排序)
