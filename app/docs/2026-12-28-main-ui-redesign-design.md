# 主界面 UI/UX 整体重做设计（原生专业工具）

## 目标
保持 macOS 原生三栏结构与 AppKit `NSTableView` 的高性能（1 万行 1Hz 刷新不掉帧），把当前「灰平、静态假数据、调试信息外露」的原型界面升级为成熟的 macOS 专业下载工具外观与交互。

## 非目标
- 不改引擎协议（仅消费已有 `/categories`）；不引入 Qt；不改 RSS 面板功能。
- 不重写表格数据层/刷新机制；不改变侧栏 + 主区 + 检查器三栏骨架。
- 不做多选批量操作（沿用现有单选上下文）。

## 视觉方向
- **气质**：克制的原生专业工具，系统语义色 + 材料层次，强调信息层级而非装饰。
- **密度**：中等偏紧凑；行高 28pt，名称列为主，数值列等宽数字并降权次要信息。
- **颜色**：只使用系统 accent/green/orange/red，不引入自造品牌色；背景用系统 `windowBackgroundColor` / `controlBackgroundColor` / `.bar`。
- **字体**：系统字体；标题 13pt semibold，行主文本 12.5pt medium，辅助说明 10.5–11pt，数字等宽 digit。

## 具体改动

### 1. 侧栏（SidebarView）
- 状态、分类、标签三段保持，但：
  - 状态项图标按语义着色（下载 accent、做种 green、错误 red、暂停/完成次级色），计数等宽数字、次级色。
  - 分类接引擎真实分类（`/categories` 拉取，按 torrent `save_path` 匹配分类名；未匹配归「未分类」）；演示模式保留 Fixtures 分类。
  - 引擎模式无标签数据时隐藏「标签」段；演示模式保留。
  - 分类/标签为空时整个 Section 隐藏；分组标题更克制。
- 侧栏宽度保持 186–280。

### 2. 表格（TorrentTable / TorrentTableController）
- 行高 24 → 28；交替行底色保留；表头保持系统样式。
- 名称列：12.5pt medium，最多两行？保持单行中段截断；无变化避免影响性能。
- 数值/速度/ETA 列：12pt monospacedDigit，零/空值使用 tertiaryLabelColor。
- 进度条：高度 5、圆角 2.5，轨道 quaternary，完成/做种 green、下载 accent、暂停/等待 secondary、校验 orange、错误 red。
- 状态列：8pt 状态圆点 + 12pt 状态文字，保持紧凑。
- 保持 `columnAutoresizingStyle` 与可见行局部刷新逻辑不变。

### 3. 检查器（InspectorView）
- 结构改为分组卡片：
  1. 头部：任务名（13pt semibold，最多 3 行）、状态胶囊 + 分类胶囊。
  2. 进度卡：大号百分比 + 进度条 + 剩余时间 / 完成状态。
  3. 指标卡：下载速度、上传速度、种子/对等、已上传、分享率、剩余时间，两列标签值，数字等宽。
  4. 元数据卡：分类、标签（无则「—」）、添加时间。
  5. 操作区：暂停/恢复、移除、选择要下载的文件（仅引擎模式），使用原生按钮样式并带图标。
- 卡片背景 `Color(nsColor: .controlBackgroundColor)` + 细描边 `Color.primary.opacity(0.06)`，圆角 10，内边距 12。
- 空状态：图表符号 + 「未选择任务」+ 操作提示，居中。

### 4. 状态栏（StatusBarView）
- 左侧：下载/上传速率图标 + 数值 + 速度曲线（保留）。
- 接着：活动数、总数，使用轻量分隔；字号统一 11pt，数字等宽。
- 右侧：引擎连接状态胶囊（绿/橙圆点 + 文案）+ 最近操作提示。
- **性能读数默认隐藏**；仅当环境变量 `TORRENT_DEBUG_PERF=1` 时显示「刷新 / 峰值」。

### 5. 工具栏与菜单（App.swift）
- 主工具栏分组：
  - 添加菜单（磁力 / .torrent / RSS）作为主要动作。
  - 传输控制组：暂停/恢复、移除，无选中任务时 `.disabled`，图标随选中任务状态切换（暂停 ↔ 继续）。
  - 视图组：显示/隐藏详情。
- 「压测」数据量菜单从主工具栏移到应用菜单「调试」子菜单（仅开发用途，不占主界面）。
- 检查器切换动画遵循「减少动态效果」偏好；非必要不加装饰动画。

### 6. 数据层小改（Store / EngineClient）
- `EngineClient` 保留 `categories()`，`EngineTorrent` 解析 `savePath`。
- Store 在引擎轮询时同步拉取分类列表；`sidebarCategories` / `sidebarTags` 改为动态数据；按 `save_path == 分类.save_path` 归类，未匹配为「未分类」。
- 演示模式维持原 Fixtures 行为，不影响截图/压测/自测脚本。

## 验证
- `swift build -c release` 与 `./build.sh release` 通过。
- 以引擎真实数据（`categories.json` 配置分类）与 `TORRENT_DEMO=1` 演示数据分别截图检查布局。
- 确认空状态、选中/未选中工具栏禁用态、窗口最小尺寸下无截断。
- 现有自测 `TORRENT_UI_SELFTEST=1`（1000/3000/10000）不回归。
