# RSS 正则规则、分类与自动落盘设计

## 目标
- 订阅规则支持正则匹配（包含 / 排除），同时兼容现有子串规则。
- 引擎提供全局「分类 → 保存目录」定义，可增删查。
- 订阅规则可指定分类；自动下载（以及 RSS 面板手动下载）命中后按分类目录落盘。

## 非目标
- 不做分类到主窗口侧栏的动态同步（保留现有静态侧栏）。
- 不做 RSS 条目已读/未读、正则替换、按分类多目录映射。
- 不做鉴权。

## 约束
- 无 Qt；沿用 bt-engine（Rust/axum/librqbit）与 bt-ui-probe（SwiftUI/AppKit）。
- 旧 `feeds.json` 必须可直接加载：新增字段有 `#[serde(default)]`，默认 `use_regex=false`、`category=None`。
- 分类配置独立存放在状态目录 `categories.json`。

## 设计

### 引擎数据与 API
- `FeedRule` 新增 `use_regex: bool`、`category: Option<String>`。
- 新增 `Category { name, save_path }`；`RssState` 增加分类列表与持久化。
- `use_regex=false`：保持现有大小写不敏感子串匹配。
- `use_regex=true`：对 `must_contain` / `must_not_contain` 使用大小写不敏感正则；非空非法正则在创建/修改规则时返回 400，不落盘。
- 新增接口：
  - `GET /categories`
  - `POST /categories` `{name, save_path}`（创建；重名 409；空名/空路径 400；目录在自动下载时按需创建）
  - `DELETE /categories/{name}`（不存在 404）
- `POST /feeds` / `POST /feeds/{id}/rule` 接受 `use_regex`、`category`；空字符串表示清除分类。
- 自动入队：若规则分类存在，则 `output_folder` 解析为分类 `save_path`；否则退回默认下载目录并记录日志。
- `POST /feeds/{id}/download` 使用该订阅分类的保存目录（ID 不存在时退回默认目录，兼容旧的 `feeds/0/download`）。

### UI（bt-ui-probe）
- RSS 面板新增「规则…」编辑弹窗：必须包含/排除、正则开关、分类选择、自动下载开关；保存调用 `setFeedRule`。
- 新增「分类…」管理弹窗：列出分类、添加（名称 + 保存路径）、删除。
- 新增订阅弹窗增加正则开关与分类选择。
- 行内「下载」与「全部下载」改用当前订阅的真实 ID。
- Swift `EngineRule` / `EngineFeed` 解码兼容新增字段。

## 验证
- `cargo test`：正则/子串匹配、非法正则、旧规则默认值、分类路径解析。
- `cargo build --release`、Swift release 构建通过。
- 本地 HTTP 端到端：创建分类、本地 RSS 服务、规则命中自动入队并检查任务 `save_path` 落到分类目录；无效正则返回 400。
