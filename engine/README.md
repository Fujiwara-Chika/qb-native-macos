# btengined

macOS 上给自用 BT 客户端用的引擎进程：librqbit 跑真会话，HTTP 暴露给 SwiftUI。

## 跑起来

```bash
cargo build --release
./target/release/btengined          # 监听 127.0.0.1:8765
```

环境变量：

| 变量 | 作用 |
| --- | --- |
| `BTENGINE_PORT` | 端口，默认 8765 |
| `BTENGINE_DOWNLOAD_DIR` | 默认下载目录，默认 `~/Downloads` |
| `BTENGINE_TRACKERS` | 逗号分隔的补种 tracker（默认内置 4 个公共 HTTP tracker） |
| `BTENGINE_NO_DHT=1` | 关 DHT（UDP 被封的网络里用） |
| `BTENGINE_LISTEN_PORT` | BT 入站监听端口，默认 `35402` |
| `BTENGINE_PEER_LIMIT` | 每任务最大连接数，默认 `20`（对齐 qB 的 MaxConnectionsPerTorrent） |
| `BTENGINE_UPLOAD_LIMIT_KBPS` | 全局上载限速，KB/s，默认 `1024`；设为 `0` 关闭限速（librqbit 没有 choking/上传槽，默认限速避免上载拖慢下载） |
| `RUST_LOG` | 日志级别，例如 `librqbit=debug,info` |

状态目录：`~/Library/Application Support/btui/`（`session/` 是 librqbit 的持久化，`feeds.json` 是 RSS 订阅）。

## HTTP 契约

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/health` | `{ok, version}` |
| GET | `/torrents` | 任务列表（下面是 `TorrentView`） |
| POST | `/torrents` | `{url \| torrent_base64, save_path?, paused?}` |
| GET | `/torrents/{id}/files` | 文件列表（`index/path/components/length/included`）与选中大小 |
| POST | `/torrents/{id}/files` | `{included:[0,2]}` 运行时改选题（librqbit `update_only_files`） |
| POST | `/torrents/{id}/pause` · `/start` | 暂停 / 恢复 |
| DELETE | `/torrents/{id}?delete_files=true` | 移除（`forget` 或连文件删） |
| GET | `/session` | 聚合速率、任务数、运行时长 |
| GET | `/feeds` | 订阅列表 |
| POST | `/feeds` | `{url, name?, interval_secs?, must_contain?, must_not_contain?, use_regex?, category?, auto_download?}`，创建时立即抓一次 |
| DELETE | `/feeds/{id}` | 删除订阅 |
| POST | `/feeds/{id}/refresh` | 立即刷新，返回 `{queued}` |
| GET | `/feeds/{id}/items` | 抓取并返回条目（带 `is_new`） |
| POST | `/feeds/{id}/rule` | 改规则 / 间隔 / 名称（含 `use_regex`、`category`） |
| POST | `/feeds/{id}/download` | `{link}` 按该订阅分类目录加入下载 |
| GET | `/categories` | 分类列表 `[{name, save_path}]` |
| POST | `/categories` | `{name, save_path}` 新建分类，重名 409 |
| DELETE | `/categories/{name}` | 删除分类，订阅保留并回退默认下载目录 |

规则匹配默认是大小写不敏感子串；`use_regex: true` 时按大小写不敏感正则匹配，非法正则在创建/更新规则时返回 400。分类配置保存在状态目录的 `categories.json`；自动/手动下载按规则分类的 `save_path` 落盘，分类不存在时回退默认下载目录。

`TorrentView` 是给人看的稳定契约，不是 librqbit 结构体的透传：

```json
{"id":0,"info_hash":"…","name":"Sintel","save_path":"…","total_bytes":129302391,
 "progress_bytes":0,"uploaded_bytes":0,"state":"downloading","finished":false,
 "error":null,"down_bps":0,"up_bps":0,"eta_secs":null,"peers":0,"seeds":0,"added_at":1794451968}
```

`state` 只有 `downloading / seeding / paused / checking / error` 五种，UI 不需要知道 librqbit 的 `live/initializing` 内部状态机。

## 没做的

- 限速、队列调度、做种比、Web seed 开关
- 按文件优先级/顺序下载（现在只有「选/不选」两态）
- RSS 条目的已读/未读状态
- 任何鉴权（绑在回环地址，本来就是给自己用的）
