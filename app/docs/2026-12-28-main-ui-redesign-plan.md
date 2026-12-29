# 主界面 UI/UX 整体重做 Implementation Plan

> Steps use checkbox (`- [ ]`) syntax. Execute inline in this session.

**Goal:** 按 `docs/2026-12-28-main-ui-redesign-design.md` 完成原生专业工具风格的主界面重做。

**Tech:** SwiftUI + AppKit NSTableView，沿用现有 Store 数据层；无 Qt。

## Global Constraints
- 保持 AppKit NSTableView 与现有局部刷新/列宽逻辑，不加高频 SwiftUI diff。
- 只使用系统语义色与系统字体；性能读数默认隐藏，`TORRENT_DEBUG_PERF=1` 才显示。
- 演示模式（`TORRENT_DEMO=1`）与真实引擎模式都必须可用。

### Task 1: 真实分类接入
- Modify `EngineClient.swift`: `EngineTorrent` 增加 `savePath` 解码。
- Modify `Store.swift`: 引擎轮询同时拉 `/categories`；新增动态 `sidebarCategories` / `sidebarTags`；按 `savePath` 匹配分类，未匹配归「未分类」；演示模式保持 Fixtures；聚合计数使用动态分类/标签。
- Verify: `swift build -c release`。

### Task 2: 侧栏与表格视觉
- Modify `SidebarView.swift`: 语义色状态图标、等宽计数、空 Section 隐藏、节标题克制。
- Modify `TorrentTable.swift`: 行高 28、进度条高度 5、名称/数字/状态字体与颜色降权。
- Verify: build + demo 截图。

### Task 3: 检查器
- Modify `InspectorView.swift`: 头部状态/分类胶囊、进度卡、指标卡、元数据卡、操作按钮区、空状态。

### Task 4: 状态栏
- Modify `StatusBarView.swift`: 速率/曲线、活动/总数、引擎状态胶囊、操作提示；性能读数仅 `TORRENT_DEBUG_PERF=1` 显示。

### Task 5: 工具栏与菜单
- Modify `App.swift`: 工具栏按添加/传输控制/视图分组，选中态禁用/切换暂停继续图标；压测菜单移到菜单栏「调试」；检查器动画遵循减少动态效果。

### Task 6: 验证
- `./build.sh release`
- 演示模式（20 条/选中行）截图；真实引擎模式截图；`TORRENT_UI_SELFTEST=1` 3000 条自测不回归。
