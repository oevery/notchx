# SwiftUI 排序（macOS 27+）

模块管理列表使用稳定模块 ID。拖动越过目标行就换位并持久化，松手、Esc 或移出只清除拖动状态。配置读写规则见[宿主契约](../.rsp/specs/design.md#呈现与偏好)。

## 适配边界

- [ReorderableContainer.swift](../App/Views/Shared/ReorderableContainer.swift) 保留 Maccy 的 `.onDrag`、`.onDragSessionUpdated`、`.onDropSessionUpdated`、本进程 item provider、上下半区判断和移动索引算法。移除上游多选与导航全局状态耦合。容器只处理纵向单项换位，业务模型、偏好写入和文件拖放各由调用方处理。
- [ModuleManagementList](../App/Settings/ModuleManagementList.swift) 用原生 SwiftUI 行渲染列表。整行可拖动，预览包含名称、开关和详情。`ModuleManagementDragModifier` 将移动前的插入索引交给 `AppState.moveModules`。沿用 Maccy `PinsView.swift` 的 `.default.speed(2)`，减少动态效果时取消换位动画。
- [自动化规则](../App/Settings/AutomationSettingsView.swift) 使用同一换位算法和独立的拖动类型。跨行只更新临时顺序，容器在接受放下时调用 `commitDrop`。保存失败、取消或移出沿用已存顺序。更多菜单和无障碍动作提供上移与下移。
- 模块的上移和下移仅在右键菜单与无障碍动作中提供，首尾禁止越界。开关与详情独立操作，浏览列表只读取现有状态。
- 模块页按 `AppState` 实例隔离恢复会话。外层视图身份相同但切换了实例时，清除旧实例的撤销记录和待确认恢复。详情页另按模块身份隔离。

适配来源为 Maccy `c700182f638d9d29bfa0aec9dc560422698854c6` 的 `Maccy/Views/ReorderableContainer.swift`。保留上游 MIT 版权与完整许可，随应用打包。[来源说明](../THIRD_PARTY_NOTICES.md#maccy) · [许可证](../Licenses/Maccy-MIT.txt)

## 验证边界

| 范围 | 检查内容 |
| --- | --- |
| Core | `ModuleReorderingTests.testModuleOrderRejectsInvalidAndNoOpMovesWithoutWritingOrder` 检查无效和无变化输入不会写入偏好 |
| DesktopUI | `ReorderableContainerTests` 通过实际处理器覆盖连续、反向、重复、自身、异类型目标及取消清理。`ModuleReorderingTests` 的界面方法使用实际列表和拖动上下文，核对首尾换位、持久化、实例切换与恢复隔离，以及中英文、宽窄窗口中的无障碍操作、开关和详情 |
| 真机 | 使用鼠标核对拖动预览、边缘滚动、实际松手、Esc 与移出表现，并体验 VoiceOver。处理器级测试无法证明系统拖动会话的完整效果 |

[测试入口](DEVELOPMENT.md#选择验证入口) · [真机清单](ACCEPTANCE.md#宿主设置与排序)
