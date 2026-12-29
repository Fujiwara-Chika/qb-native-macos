# qb-native-macos

一个实验性的 macOS 原生 BitTorrent 客户端：**SwiftUI + AppKit 表格** 做界面，**Rust + librqbit** 做引擎，通过本机回环 HTTP 通信。界面结构参考 qBittorrent 4.6.7（macOS）的布局与交互，不依赖 Qt。

> 非官方项目，与 qBittorrent / libtorrent 项目无关。仓库不包含 qBittorrent 源代码或图标；`app/build.sh` 在本机构建时若检测到已安装的 qBittorrent，会复用其图标用于本地打包，请自行确认图标/名称的使用许可。

## 当前状态

已完成并实测：

- 原生 macOS 窗口：SwiftUI 壳 + 原生工具栏（添加菜单、传输控制 `ControlGroup`、筛选框）+ AppKit `NSTableView` 传输列表（保留 3000 行 2 小时内自测路径，3000 行刷新最大约 5–7 ms）。
- 顶部 `传输 / 搜索 / RSS` 原生分段切换（在工具栏内），下方 `VSplitView`：传输列表 + 属性面板。
- 属性面板：普通（分组 `Form`、双列传输/信息）、Tracker、用户、HTTP 源、内容（原生 SwiftUI `Table` + 复选/过滤/全选）、速度（Swift Charts）。
- 搜索页空状态、RSS 页签、演示模式与真实引擎模式。
- **RSS**：订阅导入/新增/删除、刷新、条目列表（单击选中、**双击下载**、行内下载、全部下载）、正则规则、全局分类、规则自动入队到分类目录；手动下载落到引擎默认下载目录。
- **引擎（bt-engine）**：librqbit 会话、DHT、HTTP/UDP tracker（含 qBittorrent 风格公共 tracker 列表）、BT 监听端口、每任务连接数限制、上载限速、快照 HTTP API、会话持久化、文件选择、RSS 定时抓取与自动下载。
- 打包：`app/build.sh` 每次产出 `BTUIProbe.app` 与 `BTUIProbe-0.1-b<N>.dmg`（校验通过），应用图标默认复用本机 `/Applications/qbittorrent.app` 的图标。

还没做/已知问题（适合接盘继续）：

- 引擎上载限速：librqbit 没有 libtorrent 的 choking/上传槽机制，连接握手后会向每个 peer 发 Unchoke；目前用 `BTENGINE_UPLOAD_LIMIT_KBPS` 全局限速（默认 1024 KB/s）缓解，不能完全等价 qBittorrent 的 `MaxUploadsPerTorrent=4`。
- 真实 P2P 速度受网络环境影响较大；已用公开种子做过 qB 4.6.7 对照，补全 tracker 后吞吐接近，但不同时段波动明显，欢迎测速 PR。
- qBittorrent 的其余功能未实现：队列/限速界面、设置窗口、Tracker/用户/HTTP 源明细、搜索插件、限速/分享率/计划任务、标签管理、种子创建、Web seed、日志/统计、通知、macOS 集成等。
- 属性页的 Tracker / 用户 / HTTP 源目前是请求引擎未提供数据的空状态；`信息哈希 v2`、`私密` 等字段为占位。
- 引擎 fastresume 可能与外部写入文件不同步（例如 qBittorrent 同时写同一文件后），需要重新校验或拖完剩余分片。
- 仅支持 macOS 14+；发布包为 ad-hoc 签名。
- 没有自动化 UI 测试；自测脚本在 app 与 engine 中。

## 架构

```
app/ (SwiftUI + AppKit)  ──HTTP 127.0.0.1:8765──▶  engine/btengined (Rust + librqbit 9)
  BTUIProbe.app                                      会话 / DHT / tracker / RSS / 持久化
```

- `app/Sources/BTUIProbe/`：`App.swift`（窗口、工具栏、页签、菜单、生命周期）、`TorrentTable.swift`（AppKit `NSTableView` 桥）、`InspectorView.swift`（属性面板）、`RssView.swift`、`Store.swift`（`@Observable` 状态与轮询）、`EngineClient.swift`（HTTP 客户端）、`FileSelectionView.swift`。
- `engine/src/main.rs`：axum HTTP API、librqbit 会话配置（监听端口、peer_limit、上载限速、tracker 列表、DHT 缓存目录）、RSS/分类接口与持久化。
- `engine/src/rss.rs`：RSS 抓取/解析、正则/子串匹配、分类、去重与自动入队。
- `engine/README.md`：引擎 HTTP 契约与全部环境变量。
- `app/build.sh` / `app/run.sh`：构建 App+DMG / 一键启动引擎+界面。

## 构建与运行

依赖：macOS 14+、Xcode 16 / Swift 6 工具链、Rust（edition 2024）、CMake 不需要；引擎依赖 crates 由 Cargo 拉取。

```sh
# 引擎
cd engine
cargo build --release
./target/release/btengined          # 默认监听 127.0.0.1:8765，状态在 ~/Library/Application Support/btui

# 界面
cd ../app
./build.sh release                  # 产出 app/build/BTUIProbe.app 和 build/BTUIProbe-0.1-b<N>.dmg
open build/BTUIProbe.app            # 检测到引擎则自动连接，否则进入演示模式

# 或一键
./run.sh
```

引擎常用环境变量见 `engine/README.md`（`BTENGINE_PORT`、`BTENGINE_DOWNLOAD_DIR`、`BTENGINE_LISTEN_PORT`、`BTENGINE_PEER_LIMIT`、`BTENGINE_UPLOAD_LIMIT_KBPS`、`BTENGINE_TRACKERS`、`BTENGINE_NO_DHT`）。界面调试变量：`TORRENT_DEMO=1`、`TORRENT_COUNT=3000`、`TORRENT_UI_SELFTEST=1`、`TORRENT_ENGINE_URL`、`TORRENT_TAB=content`。

## 数据位置

- 引擎状态：`~/Library/Application Support/btui/`（`feeds.json`、`categories.json`、`session/`）。
- DHT 缓存：`~/Library/Caches/com.rqbit.dht/`。
- 默认下载目录：`~/Downloads`（或 `BTENGINE_DOWNLOAD_DIR`）；RSS 分类目录来自 `categories.json`，只在规则自动下载时使用；手动 RSS 下载走默认下载目录。

## 许可

本项目代码以 MIT 许可发布（见 `LICENSE`）。若复用本机 qBittorrent 的图标或名称，请自行确认对应许可证/商标要求。欢迎 issue/PR 接盘继续完善。
