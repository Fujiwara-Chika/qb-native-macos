# RSS 正则规则、分类与自动落盘 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** RSS 订阅支持正则过滤，引擎提供全局分类到保存目录映射，自动/手动 RSS 下载按分类目录落盘。

**Architecture:** `bt-engine` 在 `rss.rs` 扩展 `FeedRule` 并新增分类持久化（`categories.json`）；`main.rs` 增加 `/categories` CRUD，并把分类路径解析进 librqbit `AddTorrentOptions.output_folder`。`bt-ui-probe` 在 RSS 面板增加规则编辑和分类管理界面。

**Tech Stack:** Rust 2024 / axum / serde / regex / librqbit；SwiftUI / AppKit / URLSession。

**Spec:** `docs/2026-12-28-rss-regex-categories-design.md`

## Global Constraints
- 不用 Qt；只改 `~/Public/bt-engine` 和 `~/Public/bt-ui-probe`。
- 旧 `feeds.json` 必须兼容加载：新字段 `#[serde(default)]`，默认 `use_regex=false`、`category=None`。
- 正则匹配大小写不敏感；非法非空正则在创建/更新规则时返回 400，不落盘。
- 分类名/路径为空返回 400；重名创建返回 409；删除不存在分类返回 404。

## Review Focus
- 旧订阅（无 `use_regex`/`category` 字段）加载后仍按子串规则匹配，不丢失 seen。
- 非空非法正则不会被保存；空字符串必须清空分类。
- 分类被删除后，引用它的订阅自动下载应回退默认目录而不是失败/panic。
- 正则元字符（如 `[1080p]`、`(`）在 `use_regex=true` 下按正则语义，不误当子串。
- 手动下载使用当前订阅的 `id` 与分类目录；旧的 `feeds/0/download` 不崩溃。

---

### Task 1: 引擎规则匹配与分类模型

**Files:**
- Modify: `~/Public/bt-engine/Cargo.toml`
- Modify: `~/Public/bt-engine/src/rss.rs`
- Test: 同文件 `#[cfg(test)] mod tests`

**Interfaces:**
- `FeedRule` 新增 `pub use_regex: bool`、`pub category: Option<String>`。
- `pub struct Category { pub name: String, pub save_path: String }`。
- `pub fn validate_rule(rule: &FeedRule) -> Result<(), String>`。
- `pub struct CompiledRule` + `pub fn compile_rule(rule: &FeedRule) -> Result<CompiledRule, String>` + `CompiledRule::is_match(&self, title: &str) -> bool`。
- `pub fn matches(rule: &FeedRule, title: &str) -> bool`（保留，内部编译规则，非法规则返回 false）。
- `RssState` 新增 `pub categories: Vec<Category>`、`pub categories_path: PathBuf`；`RssState::load(feeds_path, categories_path)`；`save_categories(&self) -> anyhow::Result<()>`；`category_save_path(&self, name: &str) -> Option<&str>`。

- [ ] **Step 1: 写失败测试**（`rss.rs` 底部）：子串默认匹配；`use_regex=true` 下 `"(?i)"` 不需要也大小写不敏感且 `"1080p|720p"` 命中；非法正则 `validate_rule` 返回 Err；`matches` 非法返回 false；`serde_json::from_str::<FeedRule>(r#"{}"#)` 默认 `use_regex=false`、`category=None`。
- [ ] **Step 2: 运行 `cargo test` 确认编译/测试失败**。
- [ ] **Step 3: 在 `Cargo.toml` 添加 `regex = "1"`；实现字段/结构/函数。** `use_regex=false` 沿用子串逻辑；`true` 时用 `RegexBuilder::new(s).case_insensitive(true).build()`。`mark_checked` 用 `compile_rule` 一次编译，非法则视为不命中。`load` 兼容只有旧参数的调用（改为双参数并在 `main.rs` 调用处传入 `state_dir.join("categories.json")`）。
- [ ] **Step 4: `cargo test` 通过**。
- [ ] **Step 5: 提交**（若目录无 git 仓库则记录跳过；当前两项目都不是 git 仓库，计划执行时以构建/测试结果为准）。

### Task 2: 引擎分类 API 与自动落盘

**Files:**
- Modify: `~/Public/bt-engine/src/main.rs`

**Interfaces:**
- 路由：`GET /categories`、`POST /categories`、`DELETE /categories/{name}`；`FeedBody`/`RuleBody` 增加 `use_regex: Option<bool>`、`category: Option<String>`。
- `CategoryBody { name: String, save_path: String }`。
- `FeedView` 透传 `rule`（含新字段）。

- [ ] **Step 1: 添加失败测试**（可在 `main.rs` 内 `#[cfg(test)]` 测试解析/解析辅助函数）：`resolve_save_dir(categories, category, default) -> PathBuf`：命中返回分类路径，缺省/未知回退默认。
- [ ] **Step 2: `cargo test` 确认失败**。
- [ ] **Step 3: 实现 handlers 与校验**：创建/更新规则先 `validate_rule`，失败 400；分类 CRUD 校验空值与重名/不存在；`create_feed` 新字段默认值并保存；`refresh_one` 自动入队解析分类目录并 `create_dir_all`（失败则回退默认）；`download_item` 按 `Path(id)` 查询 feed 的分类目录（找不到 feed 时退回默认）并 `create_dir_all`。
- [ ] **Step 4: `cargo test` 与 `cargo build --release` 通过**。
- [ ] **Step 5: 本地端到端**：临时 HTTP 服务提供 RSS，curl 创建分类/订阅、非法正则返回 400、命中后 `/torrents` 的 `save_path` 为分类目录。

### Task 3: Swift 引擎客户端与新模型

**Files:**
- Modify: `~/Public/bt-ui-probe/Sources/BTUIProbe/EngineClient.swift`

**Interfaces:**
- `EngineRule` 增加 `useRegex: Bool?`、`category: String?`（解码缺省为 false/nil 的自定义 `init(from:)` 或 optional + computed）。
- `EngineCategory: Decodable, Identifiable, Hashable { name, savePath; id = name }`。
- `createFeed(url:name:mustContain:mustNotContain:useRegex:category:autoDownload:)`。
- `setFeedRule(id:mustContain:mustNotContain:useRegex:category:autoDownload:)`。
- `categories() async throws -> [EngineCategory]`、`createCategory(name:savePath:)`、`deleteCategory(name:)`。
- `download(feedId:link:)` 请求 `feeds/{feedId}/download`。

- [ ] **Step 1-4:** 修改后运行 `swift build -c release` 确认通过。

### Task 4: RSS 界面规则编辑与分类管理

**Files:**
- Modify: `~/Public/bt-ui-probe/Sources/BTUIProbe/RssView.swift`

**Interfaces:** 复用 Task 3 客户端方法。

- [ ] **Step 1:** 新增订阅弹窗加 `newRegex` Toggle 与分类 Picker（无/已有分类），传 `useRegex`/`category`。
- [ ] **Step 2:** 选中订阅工具栏加「规则…」「分类…」；规则弹窗可编辑包含/排除/正则开关/分类/自动下载并保存，成功后刷新 feed 并重新加载条目。
- [ ] **Step 3:** 分类管理弹窗列出分类（名称 + 保存路径）、添加、删除；删除后刷新 feeds/分类。
- [ ] **Step 4:** 手动下载传真实 `feedId`；`downloadAll` 同样使用选中订阅 id。
- [ ] **Step 5:** `./build.sh release` 通过，重启 app 检查界面。

### Task 5: 整体验证

- [ ] `cd ~/Public/bt-engine && cargo test && cargo build --release`
- [ ] `cd ~/Public/bt-ui-probe && ./build.sh release`
- [ ] 重启 `btengined` + `BTUIProbe.app`，截图确认 RSS 面板规则/分类入口，并验证新增功能。
