# BTUIProbe — qBittorrent 式 macOS 原生界面原型

一个可运行的原生 macOS 界面骨架，用来验证「qb 的三栏 + 高密度表格 + 检查器 + 分组右键菜单」这套 UX 能否用 **SwiftUI 外壳 + AppKit NSTableView** 做出来，并且在 1 万条数据、200ms 刷新一次的情况下不掉帧。

已接入同仓库的 `engine/`（btengined，Rust + librqbit），支持演示假数据与真实引擎两种模式。


## 运行

```bash
cd ~/Public/bt-ui-probe
./build.sh            # debug，同时生成 App 和 DMG
./build.sh release    # release，同时生成 App 和 DMG
open build/BTUIProbe.app
```

每次 `build.sh` 都会：
- 组装 `build/BTUIProbe.app`（CFBundleName 为 qBittorrent，图标复用 `/Applications/qbittorrent.app` 的 `qbittorrent_mac.icns`）。
- 递增 `build/.build_number` 并写入 `CFBundleVersion`。
- 生成并 `hdiutil verify` 校验 `build/BTUIProbe-0.1-b<N>.dmg`，内容包含 App 与 `/Applications` 拖放链接。

只用 SwiftPM + 系统 SDK，没有 xcodeproj，Xcode 16.2 / Swift 6 工具链以 Swift 5 语言模式编译，最低 macOS 14。

环境变量（调试/测量用）：

| 变量 | 作用 |
| --- | --- |
| `TORRENT_COUNT=3000` | 启动时的假数据条数（默认 3000） |
| `TORRENT_UI_SELFTEST=1` | 自动滚动 3 秒测帧，打印读数后退出 |
| `TORRENT_SELECT_ROW=11` | 启动时选中第 n 行（截图用） |
| `TORRENT_NO_SCROLL=1` | 自测时不滚动（对照组） |
| `TORRENT_NO_LOAD=1` | 不加载任何数据 |

## 结构

```
Sources/BTUIProbe/
├── App.swift           @main App、RootView 三栏、toolbar、菜单、SelfTest
├── Models.swift        Torrent / TorrentStatus / SidebarFilter / Fixtures
├── Store.swift         ObservableObject 数据层、tick 定时器、排序筛选、聚合
├── TorrentTable.swift  NSViewRepresentable + NSTableView（列、进度条单元格、右键菜单）
├── SidebarView.swift   状态 / 分类 / 标签三段 source list
├── InspectorView.swift 右侧详情（手写栏位，不是 .inspector）
├── StatusBarView.swift 状态栏 + Canvas 速度曲线
└── Formatters.swift    大小 / 速率 / ETA / 百分比 / 分享率格式化
```

## 三个关键决定

**1. 表格用 AppKit，外壳用 SwiftUI。**
SwiftUI `Table` 在「全表重建」路径上无法只刷新可见行，3000 行 200ms 一刷必然掉帧。这里 `NSTableView` 只允许 store 改约 160 条数据，刷新走 `reloadData(forRowIndexes:columnIndexes:)`，行索引取 `rows(in: visibleRect)` 与变更集求交集——屏幕外的行完全不碰。

**2. 数据层是普通数组，不进 `@Published`。**
`@Published` 的 `objectWillChange` 会让 SwiftUI 在每次 tick 重算视图树（实测抖动明显）。这里 store 只发布聚合数字（速度、计数、性能读数）给状态栏/侧栏，行数据通过回调直接驱动表格。聚合本身每次 tick 重算，成本见下表。

**3. 侧栏详情不用 SwiftUI `.inspector`。**
`.inspector` 内部是 `NSSplitViewController`，和内嵌的 `NSTableView` 一起会在布局过程中触发

```
It's not legal to call -layoutSubtreeIfNeeded on a view which is already being laid out
```

去掉 `.inspector`、把内容换成空 `Text` 都仍然复现（只把 inspector 换掉才消失），换成手写 `HStack` 右侧栏 + `.transition(.move)` 后警告彻底消失。**这是 WebKit 之外 AppKit 里最典型的布局递归**，值得记住：SwiftUI 容器 + AppKit 子视图的组合里，`NSSplitViewController` 是雷区。

## 性能读数

release 构建，`TORRENT_UI_SELFTEST=1`，每档跑一次（数值为一次采样的典型量级，不是基准测试套件）：

| 数据量 | 每次 tick（主线程，含重算聚合 + 刷新可见行） | 每帧滚动耗时 | 可见行 reload |
| --- | --- | --- | --- |
| 1,000 | 1.23 ms (max) | 0.18 ms | 0.5–2 ms |
| 3,000 | 3.87 ms (max) | 0.13 ms | 0.5–2 ms |
| 10,000 | 9.34 ms (max) | 0.20 ms | 1–4 ms |

**怎么读这张表**：60fps 的预算是 16.6ms。1 万条时 tick 吃掉 9.3ms，加上绘制仍在预算内；3000 条（qb 用户的典型量级）只占 3.9ms。滚动耗时与数据量无关，说明 cell 复用生效——这行是「NSTableView 而不是 SwiftUI Table」的直接证据。

**自测里的 `maxGap≈30–60ms` 不要当成掉帧。**`slow(>22ms)=16` 在「不滚动」的对照组里也是 16 次：macOS 的 60Hz Timer 会被系统合并（coalescing），间隔统计本身不可信。要看的是上面的**工作耗时**，不是 Timer 间隔。

## 已知噪声

`Application performed a reentrant operation in its NSTableView delegate. This warning will become an assert in the future.`

只出现一次，日志里不影响功能。做了对照实验：去掉首行默认选中、去掉初始 `reloadAll`、彻底不挂行变更回调、完全不加载数据——全都仍出现；去掉 `NavigationSplitView` 才消失。也就是说这是 **SwiftUI `NavigationSplitView` 与内嵌 `NSTableView` 的互操作噪声**，不是我们的 reload 路径造成的。等价的最小复现（裸 SwiftPM 工程、空 NSTableView + 60Hz reload）复现不出来，所以没有更干净的规避方式，记录在此。真到 Apple 把它变成 assert 时，替代方案是把整个左侧栏也从 SwiftUI 换成 `NSSplitViewController` + `NSOutlineView`（本来就该这样做，见下）。

## 真引擎已经接上了

UI 不再是假数据。结构变成了两个进程：

```
bt-ui-probe.app  ──HTTP(127.0.0.1:8765)──▶  btengined（Rust + librqbit 9.1）
SwiftUI 画界面                              真正的 BT 会话 / RSS 抓取 / 自动入队
```

- 引擎在 `~/Public/bt-engine`（独立 cargo 工程），`./run.sh` 一次把两个都拉起来。
- UI 启动时先 `GET /health`：连得上就用引擎数据，连不上自动退回演示数据（所以压测和截图流程没被破坏）。强制演示：`TORRENT_DEMO=1`。
- 界面每秒轮询一次 `GET /torrents`，走的是和假数据完全相同的 `rebuildRows()` + `reloadVisible` 路径——这就是为什么换数据源没有动 UI 层。

引擎给的 JSON 是一份**自己定义的稳定契约**（`TorrentView {id, info_hash, name, save_path, total_bytes, progress_bytes, uploaded_bytes, state, finished, error, down_bps, up_bps, eta_secs, peers, seeds, added_at}`），不是把 librqbit 的内部结构直接透传——库换版本时只需要改 `src/main.rs` 里的翻译层，Swift 侧不动。

已验证：添加 magnet / .torrent、暂停 / 恢复、移除（连文件或不连）、重启后任务与订阅都还在（librqbit 的 JSON persistence + `feeds.json`）。

## 只下文件夹里的一部分

文件夹种子（番剧 batch 那种）在这里是一棵和 qBittorrent 一样的树：右键行，或者点右侧检查器里的「选择要下载的文件…」。

对着 qb 4.6.7 抄的形态（截图 `docs/file-selection.png`）：

- 树的正上方左边是「选择所有 / 全不选」，右边是「过滤文件…」输入框；不是把全选按钮放到对话框底部；
- 列头「名称 / 总大小」，行高 22pt、交替行底色，文件夹行有折叠箭头，复选框在最左；
- 勾文件夹 = 勾整棵子树，部分选中时文件夹显示成三态（横杠）——用 `NSButton.allowsMixedState` 实现，SwiftUI 的 `Toggle` 没有 mixed；
- 树的根节点就是种子本身（显示合计大小），勾它等于全选；
- 底部只有一条汇总「已选 N 个 · 1.8 GB」和「取消 / 确定」，与 qb 的底部按钮位置一致。

qb 的表头还有「剩余 / 下载优先级 / 进度 / 可用性」四列，这里没有：librqbit 的 `TorrentDetailsResponseFile` 只有 `name / components / length / included / attributes`，没有单文件进度和可用性。与其编一个 0% 出来，不如少一列。

- 应用之后引擎会重算 `total_bytes`——进度条、剩余时间、速度都只按选中的那部分算，没选的文件不占带宽也不落盘。

引擎侧对应 `GET /torrents/{id}/files`（返回每个文件的 `index / path / components / length / included`）和 `POST /torrents/{id}/files {"included":[0,2]}`，后者直接调 librqbit 的运行时 `update_only_files`，所以**已经加进队列的种子也能改选题**，不用删了重下。

一个容易踩的点：文件 `index` 是种子里的原始顺序，不等于界面上按文件名排的顺序（番剧 batch 里 01 常常不是第 0 个）。界面只负责显示排序，回传的永远是 `index`，这样不会串行。实测：选界面上的 01、02 → 回传 `[1, 10]` → 引擎 `selected_bytes` 1.30 GB、`total_bytes` 1239 MB，与界面显示的 1.2 GB 对得上。

## RSS

按 qb 的模型做，但只留了日常够用的部分：

- **订阅**：URL + 刷新间隔（最小 60 秒）+ 上次检查时间 + 上次错误。后台每 30 秒巡检一次到点的订阅。
- **规则**：必须包含 / 必须排除（默认大小写不敏感子串，可开启大小写不敏感正则）+ 命中后是否自动下载。
- **分类与自动落盘**：工具栏「分类…」维护「分类名 → 保存路径」；订阅规则（「规则…」）可选分类，自动下载和 RSS 面板手动下载都会落到该分类目录。
- **去重**：按条目 id（没有 id 就用标题|链接），存进订阅里，重启也不会重复下载。
- **入口**：工具栏「添加」菜单 →「RSS 订阅…」，面板里左侧订阅、右侧条目、单条「下载」或「全部下载」。首次订阅时已有的条目只标记为已见、不会自动下载（避免一订阅就冲进几十个旧种）。

`GET /feeds`、`POST /feeds`、`POST /feeds/{id}/refresh`、`GET /feeds/{id}/items`、`POST /feeds/{id}/rule`、`POST /feeds/{id}/download`。

## 沙盒里验不了的部分

这台机器上 agent 的 shell 走的是拦截式网络：TCP/HTTP(S) 正常，**UDP 全部超时**（DHT 和 udp:// tracker 都连不上），HTTPS 证书链也会被中间人换成非目标域名的证书。所以：

- 引擎能列出任务、能解析 `.torrent` 元数据、能算进度和速率——这些都在真数据上验证过；
- 但**没能验证真实 peer 握手**（这需要 UDP 或者能直连的 TCP peer）。

这不是代码问题：你自己在 Terminal / Finder 里跑 `btengined`，走的是系统网络栈，UDP 是通的。第一次真跑时先拿一个热门合法种子（比如 Debian netinst）试，能看到 种子/对等 从 0 变正就说明链路通了。

引擎还留了两个开关应对「种子文件里只有 udp tracker」的情况：`BTENGINE_TRACKERS`（补一组 HTTP tracker，默认已内置 4 个）和 `BTENGINE_NO_DHT=1`（关掉 DHT，省得在封 UDP 的网络里刷 bootstrap 失败日志）。

## 附：这份原型没有做的事

- 没有拖放排序、没有多选批量菜单（单行右键已实现）
- 没有列宽/列显示持久化（重启还原默认）
- 没有真实的速度图历史（状态栏曲线用的是 72 点环形缓冲，假数据）
- 没有深色模式适配测试（用的是语义色，理论上跟随系统）
