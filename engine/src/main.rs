//! btengined — 一个瘦瘦的本地 BitTorrent 引擎进程。
//!
//! 它只做三件事：
//!   1. 用 librqbit 跑真正的 BT 会话（DHT / tracker / uTP / TCP）；
//!   2. 把 session 状态整理成一份给 UI 用的、稳定的 JSON（不暴露 librqbit 内部结构）；
//!   3. 监听 127.0.0.1 上的 HTTP，供 SwiftUI 客户端轮询和下发操作。
//!
//! 绑回环地址，不做鉴权——这是给自己用的单机守护进程，不是服务端。

use std::{
    collections::{HashMap, HashSet},
    net::{Ipv6Addr, SocketAddr},
    num::NonZeroU32,
    path::PathBuf,
    sync::{Arc, Mutex},
    time::SystemTime,
};

use anyhow::Context;
use axum::{
    extract::{Path, Query, State},
    http::StatusCode,
    routing::{get, post},
    Json, Router,
};
use librqbit::{
    api::{Api, ApiTorrentListOpts},
    AddTorrent, AddTorrentOptions, ListenerMode, ListenerOptions, Session, SessionOptions,
    SessionPersistenceConfig,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::sync::{mpsc::UnboundedSender, Mutex as AsyncMutex};

mod rss;

// MARK: - 对 UI 的稳定契约

#[derive(Serialize)]
struct TorrentView {
    id: usize,
    info_hash: String,
    name: String,
    save_path: String,
    total_bytes: u64,
    progress_bytes: u64,
    uploaded_bytes: u64,
    /// downloading / seeding / paused / checking / error
    state: String,
    finished: bool,
    error: Option<String>,
    down_bps: u64,
    up_bps: u64,
    eta_secs: Option<u64>,
    peers: u32,
    seeds: u32,
    added_at: u64,
}

#[derive(Serialize)]
struct TorrentListView {
    torrents: Vec<TorrentView>,
}

#[derive(Serialize)]
struct SessionView {
    down_bps: u64,
    up_bps: u64,
    torrent_count: usize,
    uptime_secs: u64,
}

#[derive(Clone)]
struct AppState {
    api: Arc<Api>,
    rss: Arc<AsyncMutex<rss::RssState>>,
    download_dir: PathBuf,
    /// 引擎没有「添加时间」的概念，这里记第一次见到 torrent 的时刻（用来排「最近添加」）。
    seen_at: Arc<Mutex<HashMap<usize, u64>>>,
}

/// 解析 RSS 规则分类对应的保存目录；没有分类或分类已被删除时回退默认目录。
fn resolve_save_dir(
    categories: &[rss::Category],
    category: Option<&str>,
    default: &std::path::Path,
) -> PathBuf {
    let Some(name) = category.map(str::trim).filter(|s| !s.is_empty()) else {
        return default.to_path_buf();
    };
    categories
        .iter()
        .find(|c| c.name == name)
        .map(|c| PathBuf::from(&c.save_path))
        .unwrap_or_else(|| default.to_path_buf())
}

struct AutoQueuePlan {
    paused: bool,
    category: Option<String>,
    categories: Vec<rss::Category>,
}

/// 抓取完成后按「此刻」的规则与分类决定是否自动入队，避免使用抓取前的旧快照。
fn auto_queue_plan(
    state: &rss::RssState,
    feed_id: u64,
    allow_auto: bool,
) -> Option<AutoQueuePlan> {
    let feed = state.get(feed_id)?;
    if !allow_auto || !feed.rule.auto_download {
        return None;
    }
    Some(AutoQueuePlan {
        paused: feed.rule.add_paused,
        category: feed.rule.category.clone(),
        categories: state.categories.clone(),
    })
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or_default()
}

fn f64_of(v: &Value, path: &[&str]) -> Option<f64> {
    let mut cur = v;
    for k in path {
        cur = cur.get(k)?;
    }
    cur.as_f64()
}

/// 把 librqbit 的 TorrentStats（serde 形状）翻译成 UI 契约。
/// 这样 Swift 侧不会因为 librqbit 内部字段改名而炸。
fn view_from_details(
    details: Value,
    seen_at: &Mutex<HashMap<usize, u64>>,
    now: u64,
) -> Option<TorrentView> {
    let id = details.get("id")?.as_u64()? as usize;
    let info_hash = details.get("info_hash")?.as_str()?.to_owned();
    let name = details
        .get("name")
        .and_then(|v| v.as_str())
        .unwrap_or("(正在解析元数据)")
        .to_owned();
    let save_path = details
        .get("output_folder")
        .and_then(|v| v.as_str())
        .unwrap_or_default()
        .to_owned();

    let stats = details.get("stats")?;
    let total_bytes = stats
        .get("total_bytes")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    let progress_bytes = stats
        .get("progress_bytes")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    let uploaded_bytes = stats
        .get("uploaded_bytes")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    let finished = stats
        .get("finished")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let error = stats
        .get("error")
        .and_then(|v| v.as_str())
        .map(str::to_owned);

    let raw_state = stats
        .get("state")
        .and_then(|v| v.as_str())
        .unwrap_or("initializing");
    let state = if error.is_some() {
        "error"
    } else if raw_state == "live" {
        if finished { "seeding" } else { "downloading" }
    } else if raw_state == "paused" {
        "paused"
    } else if raw_state == "error" {
        "error"
    } else {
        "checking"
    }
    .to_owned();

    let down_bps = f64_of(stats, &["live", "download_speed", "mbps"])
        .map(|m| (m * 1024.0 * 1024.0) as u64)
        .unwrap_or(0);
    let up_bps = f64_of(stats, &["live", "upload_speed", "mbps"])
        .map(|m| (m * 1024.0 * 1024.0) as u64)
        .unwrap_or(0);
    let eta_secs = f64_of(stats, &["live", "time_remaining", "duration", "secs"])
        .map(|s| s as u64)
        .filter(|s| *s > 0 && *s < 86_400 * 30);
    let peers = f64_of(stats, &["live", "snapshot", "peer_stats", "live"]).unwrap_or(0.0) as u32;
    let seeds = f64_of(
        stats,
        &["live", "snapshot", "peer_stats", "live_seeders"],
    )
    .unwrap_or(0.0) as u32;

    let added_at = {
        let mut map = seen_at.lock().unwrap();
        *map.entry(id).or_insert(now)
    };

    Some(TorrentView {
        id,
        info_hash,
        name,
        save_path,
        total_bytes,
        progress_bytes,
        uploaded_bytes,
        state,
        finished,
        error,
        down_bps,
        up_bps,
        eta_secs,
        peers,
        seeds,
        added_at,
    })
}

/// 单个文件在种子里的条目。文件夹种子 = 多个 file，勾选就是决定哪些 file 参与下载。
#[derive(Serialize)]
struct FileView {
    index: usize,
    path: String,
    components: Vec<String>,
    length: u64,
    included: bool,
}

// MARK: - handlers

async fn health() -> Json<Value> {
    Json(json!({ "ok": true, "version": env!("CARGO_PKG_VERSION") }))
}

async fn list_torrents(State(st): State<AppState>) -> Json<TorrentListView> {
    let list = st
        .api
        .api_torrent_list_ext(ApiTorrentListOpts { with_stats: true });
    let now = now_secs();
    let torrents = serde_json::to_value(&list)
        .ok()
        .and_then(|v| v.get("torrents").cloned())
        .and_then(|v| v.as_array().cloned())
        .unwrap_or_default()
        .into_iter()
        .filter_map(|t| view_from_details(t, &st.seen_at, now))
        .collect();
    Json(TorrentListView { torrents })
}

async fn session_stats(State(st): State<AppState>) -> Json<SessionView> {
    let s = serde_json::to_value(st.api.api_session_stats()).unwrap_or(Value::Null);
    let down = f64_of(&s, &["download_speed", "mbps"]).unwrap_or(0.0);
    let up = f64_of(&s, &["upload_speed", "mbps"]).unwrap_or(0.0);
    let count = st
        .api
        .api_torrent_list_ext(ApiTorrentListOpts { with_stats: false })
        .torrents
        .len();
    Json(SessionView {
        down_bps: (down * 1024.0 * 1024.0) as u64,
        up_bps: (up * 1024.0 * 1024.0) as u64,
        torrent_count: count,
        uptime_secs: f64_of(&s, &["uptime_seconds"]).unwrap_or(0.0) as u64,
    })
}

async fn torrent_files(
    State(st): State<AppState>,
    Path(id): Path<usize>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let details = st
        .api
        .api_torrent_details(librqbit::api::TorrentIdOrHash::Id(id))
        .map_err(|e| {
            (
                StatusCode::NOT_FOUND,
                Json(json!({ "error": format!("{e:#}") })),
            )
        })?;
    let files: Vec<FileView> = details
        .files
        .unwrap_or_default()
        .into_iter()
        .enumerate()
        .map(|(index, f)| FileView {
            index,
            path: f.name.clone(),
            components: f.components,
            length: f.length,
            included: f.included,
        })
        .collect();
    let selected_bytes: u64 = files.iter().filter(|f| f.included).map(|f| f.length).sum();
    let total_bytes: u64 = files.iter().map(|f| f.length).sum();
    Ok(Json(json!({
        "files": files,
        "selected_bytes": selected_bytes,
        "total_bytes": total_bytes,
    })))
}

#[derive(Deserialize)]
struct FilesBody {
    included: Vec<usize>,
}

async fn set_torrent_files(
    State(st): State<AppState>,
    Path(id): Path<usize>,
    Json(body): Json<FilesBody>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    if body.included.is_empty() {
        return Err((
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": "至少要保留一个文件" })),
        ));
    }
    let only: HashSet<usize> = body.included.into_iter().collect();
    match st
        .api
        .api_torrent_action_update_only_files(librqbit::api::TorrentIdOrHash::Id(id), &only)
        .await
    {
        Ok(_) => Ok(Json(json!({ "ok": true, "selected": only.len() }))),
        Err(e) => Err((
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": format!("{e:#}") })),
        )),
    }
}

#[derive(Deserialize)]
struct AddBody {
    /// magnet: 链接，或者 .torrent 的本地路径
    url: Option<String>,
    /// .torrent 文件的 Base64（UI 拖进来时用）
    torrent_base64: Option<String>,
    save_path: Option<String>,
    paused: Option<bool>,
}

async fn add_torrent(
    State(st): State<AppState>,
    Json(body): Json<AddBody>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let err = |code: StatusCode, msg: String| (code, Json(json!({ "error": msg })));

    let add = if let Some(b64) = body.torrent_base64 {
        let bytes = decode_base64(&b64)
            .map_err(|e| err(StatusCode::BAD_REQUEST, format!("torrent_base64 解码失败: {e}")))?;
        AddTorrent::TorrentFileBytes(bytes.into())
    } else if let Some(url) = body.url {
        AddTorrent::from_url(url)
    } else {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "需要 url 或 torrent_base64 之一".into(),
        ));
    };

    let opts = AddTorrentOptions {
        paused: body.paused.unwrap_or(false),
        overwrite: true,
        output_folder: body.save_path,
        ..Default::default()
    };

    match st.api.api_add_torrent(add, Some(opts)).await {
        Ok(resp) => {
            let v = serde_json::to_value(&resp).unwrap_or(Value::Null);
            let id = v.get("id").cloned().unwrap_or(Value::Null);
            Ok(Json(json!({ "id": id, "details": v })))
        }
        Err(e) => Err(err(StatusCode::BAD_REQUEST, format!("{e:#}"))),
    }
}

async fn pause_torrent(
    State(st): State<AppState>,
    Path(id): Path<usize>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    match st
        .api
        .api_torrent_action_pause(librqbit::api::TorrentIdOrHash::Id(id))
        .await
    {
        Ok(_) => Ok(Json(json!({ "ok": true }))),
        Err(e) => Err((
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": format!("{e:#}") })),
        )),
    }
}

async fn start_torrent(
    State(st): State<AppState>,
    Path(id): Path<usize>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    match st
        .api
        .api_torrent_action_start(librqbit::api::TorrentIdOrHash::Id(id))
        .await
    {
        Ok(_) => Ok(Json(json!({ "ok": true }))),
        Err(e) => Err((
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": format!("{e:#}") })),
        )),
    }
}

#[derive(Deserialize)]
struct DeleteQuery {
    #[serde(default)]
    delete_files: bool,
}

async fn delete_torrent(
    State(st): State<AppState>,
    Path(id): Path<usize>,
    Query(q): Query<DeleteQuery>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let idx = librqbit::api::TorrentIdOrHash::Id(id);
    let res = if q.delete_files {
        st.api.api_torrent_action_delete(idx).await
    } else {
        st.api.api_torrent_action_forget(idx).await
    };
    match res {
        Ok(_) => {
            st.seen_at.lock().unwrap().remove(&id);
            Ok(Json(json!({ "ok": true })))
        }
        Err(e) => Err((
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": format!("{e:#}") })),
        )),
    }
}

/// 极简 base64 解码，避免为了一个 .torrent 上传拖一个依赖进来。
fn decode_base64(s: &str) -> Result<Vec<u8>, String> {
    let table: [i8; 256] = {
        let mut t = [-1i8; 256];
        let alphabet = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let mut i = 0;
        while i < alphabet.len() {
            t[alphabet[i] as usize] = i as i8;
            i += 1;
        }
        t
    };
    let s: Vec<u8> = s.bytes().filter(|b| !b.is_ascii_whitespace()).collect();
    if s.len() % 4 != 0 {
        return Err(format!("长度 {} 不是 4 的倍数", s.len()));
    }
    let mut out = Vec::with_capacity(s.len() / 4 * 3);
    for chunk in s.chunks(4) {
        let mut buf = [0u8; 4];
        let mut pad = 0;
        for (i, &b) in chunk.iter().enumerate() {
            if b == b'=' {
                pad += 1;
                buf[i] = 0;
            } else {
                let v = table[b as usize];
                if v < 0 {
                    return Err(format!("非法字符 {}", b as char));
                }
                buf[i] = v as u8;
            }
        }
        out.push((buf[0] << 2) | (buf[1] >> 4));
        if pad < 2 {
            out.push((buf[1] << 4) | (buf[2] >> 2));
        }
        if pad < 1 {
            out.push((buf[2] << 6) | buf[3]);
        }
    }
    Ok(out)
}

// MARK: - RSS handlers

async fn list_feeds(State(st): State<AppState>) -> Json<Vec<rss::FeedView>> {
    let r = st.rss.lock().await;
    Json(r.feeds.iter().map(rss::FeedView::from).collect())
}

#[derive(Deserialize)]
struct FeedBody {
    url: String,
    name: Option<String>,
    interval_secs: Option<u64>,
    must_contain: Option<String>,
    must_not_contain: Option<String>,
    use_regex: Option<bool>,
    category: Option<String>,
    auto_download: Option<bool>,
}

fn normalize_category(v: Option<String>) -> Option<String> {
    v.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty())
}

async fn create_feed(
    State(st): State<AppState>,
    Json(body): Json<FeedBody>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let err = |code: StatusCode, msg: String| (code, Json(json!({ "error": msg })));

    let rule = rss::FeedRule {
        must_contain: body.must_contain,
        must_not_contain: body.must_not_contain,
        use_regex: body.use_regex.unwrap_or(false),
        category: normalize_category(body.category),
        auto_download: body.auto_download.unwrap_or(false),
        add_paused: false,
    };
    if let Err(e) = rss::validate_rule(&rule) {
        return Err(err(StatusCode::BAD_REQUEST, e));
    }

    let feed = {
        let mut r = st.rss.lock().await;
        let feed = rss::Feed {
            id: r.next_id(),
            url: body.url.trim().to_owned(),
            name: body
                .name
                .filter(|s| !s.trim().is_empty())
                .unwrap_or_else(|| "新订阅".to_owned()),
            interval_secs: body.interval_secs.unwrap_or(900).max(60),
            last_checked: None,
            last_error: None,
            rule,
            seen: Vec::new(),
        };
        r.feeds.push(feed.clone());
        r.save().map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}")))?;
        feed
    };

    // 立刻抓一次，让用户马上看到条目、也顺便验证 URL 是否有效。
    if let Err(e) = refresh_one(&st, feed.id, false).await {
        let mut r = st.rss.lock().await;
        if let Some(f) = r.get_mut(feed.id) {
            f.last_error = Some(format!("{e:#}"));
        }
        let _ = r.save();
        return Err(err(StatusCode::BAD_REQUEST, format!("抓取失败: {e:#}")));
    }

    let view = {
        let r = st.rss.lock().await;
        r.get(feed.id).map(rss::FeedView::from)
    };
    Ok(Json(json!({ "feed": view })))
}

async fn delete_feed(
    State(st): State<AppState>,
    Path(id): Path<u64>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let mut r = st.rss.lock().await;
    r.feeds.retain(|f| f.id != id);
    r.save().map_err(|e| {
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({ "error": format!("{e:#}") })),
        )
    })?;
    Ok(Json(json!({ "ok": true })))
}

async fn refresh_feed(
    State(st): State<AppState>,
    Path(id): Path<u64>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    match refresh_one(&st, id, true).await {
        Ok(n) => Ok(Json(json!({ "ok": true, "queued": n }))),
        Err(e) => Err((
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": format!("{e:#}") })),
        )),
    }
}

async fn feed_items(
    State(st): State<AppState>,
    Path(id): Path<u64>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let feed = {
        let r = st.rss.lock().await;
        r.get(id).cloned()
    }
    .ok_or((
        StatusCode::NOT_FOUND,
        Json(json!({ "error": "订阅不存在" })),
    ))?;

    let r = st.rss.lock().await;
    let mut items = r
        .fetch(&feed)
        .await
        .map_err(|e| (StatusCode::BAD_REQUEST, Json(json!({ "error": format!("{e:#}") }))))?;
    for it in &mut items {
        it.is_new = !feed.seen.iter().any(|k| k == &it.key);
    }
    Ok(Json(json!({ "items": items })))
}

#[derive(Deserialize)]
struct RuleBody {
    must_contain: Option<String>,
    must_not_contain: Option<String>,
    use_regex: Option<bool>,
    category: Option<String>,
    auto_download: Option<bool>,
    interval_secs: Option<u64>,
    name: Option<String>,
}

async fn update_rule(
    State(st): State<AppState>,
    Path(id): Path<u64>,
    Json(body): Json<RuleBody>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let mut r = st.rss.lock().await;
    let Some(feed) = r.get_mut(id) else {
        return Err((
            StatusCode::NOT_FOUND,
            Json(json!({ "error": "订阅不存在" })),
        ));
    };
    let mut new_rule = feed.rule.clone();
    if let Some(v) = body.must_contain {
        new_rule.must_contain = if v.trim().is_empty() { None } else { Some(v) };
    }
    if let Some(v) = body.must_not_contain {
        new_rule.must_not_contain = if v.trim().is_empty() { None } else { Some(v) };
    }
    if let Some(v) = body.use_regex {
        new_rule.use_regex = v;
    }
    if let Some(v) = body.category {
        new_rule.category = normalize_category(Some(v));
    }
    if let Some(v) = body.auto_download {
        new_rule.auto_download = v;
    }
    if let Err(e) = rss::validate_rule(&new_rule) {
        return Err((
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": e })),
        ));
    }
    feed.rule = new_rule;
    if let Some(v) = body.interval_secs {
        feed.interval_secs = v.max(60);
    }
    if let Some(v) = body.name {
        if !v.trim().is_empty() {
            feed.name = v;
        }
    }
    let view = rss::FeedView::from(&*feed);
    r.save().map_err(|e| {
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({ "error": format!("{e:#}") })),
        )
    })?;
    Ok(Json(json!({ "feed": view })))
}

// MARK: - 分类 handlers

#[derive(Deserialize)]
struct CategoryBody {
    name: String,
    save_path: String,
}

async fn list_categories(State(st): State<AppState>) -> Json<Vec<rss::Category>> {
    let r = st.rss.lock().await;
    Json(r.categories.clone())
}

async fn create_category(
    State(st): State<AppState>,
    Json(body): Json<CategoryBody>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let name = body.name.trim().to_owned();
    let save_path = body.save_path.trim().to_owned();
    if name.is_empty() || save_path.is_empty() {
        return Err((
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": "分类名和保存路径不能为空" })),
        ));
    }
    let mut r = st.rss.lock().await;
    if r.categories.iter().any(|c| c.name == name) {
        return Err((
            StatusCode::CONFLICT,
            Json(json!({ "error": "分类已存在" })),
        ));
    }
    let category = rss::Category { name, save_path };
    r.categories.push(category.clone());
    r.save_categories().map_err(|e| {
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({ "error": format!("{e:#}") })),
        )
    })?;
    Ok(Json(json!({ "category": category })))
}

async fn delete_category(
    State(st): State<AppState>,
    Path(name): Path<String>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let mut r = st.rss.lock().await;
    let Some(pos) = r.categories.iter().position(|c| c.name == name) else {
        return Err((
            StatusCode::NOT_FOUND,
            Json(json!({ "error": "分类不存在" })),
        ));
    };
    r.categories.remove(pos);
    r.save_categories().map_err(|e| {
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({ "error": format!("{e:#}") })),
        )
    })?;
    Ok(Json(json!({ "ok": true })))
}

#[derive(Deserialize)]
struct DownloadBody {
    link: String,
}

async fn download_item(
    State(st): State<AppState>,
    Path(id): Path<u64>,
    Json(body): Json<DownloadBody>,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    // 手动下载（双击/下载按钮/全部下载）固定落到默认下载目录；
    // 只有规则自动下载才按订阅分类的保存目录落盘。
    let _ = id;
    let dir = st.download_dir.clone();
    if let Err(e) = std::fs::create_dir_all(&dir) {
        tracing::warn!("创建默认下载目录 {} 失败: {e:#}", dir.display());
    }
    let opts = AddTorrentOptions {
        overwrite: true,
        output_folder: Some(dir.to_string_lossy().into_owned()),
        ..Default::default()
    };
    match st
        .api
        .api_add_torrent(AddTorrent::from_url(body.link), Some(opts))
        .await
    {
        Ok(_) => Ok(Json(json!({ "ok": true }))),
        Err(e) => Err((
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": format!("{e:#}") })),
        )),
    }
}

/// 抓一个订阅：更新 seen / last_checked，按规则自动入队，返回入队数量。
async fn refresh_one(st: &AppState, id: u64, allow_auto: bool) -> anyhow::Result<usize> {
    let feed = {
        let r = st.rss.lock().await;
        r.get(id).cloned().context("订阅不存在")?
    };

    let items = {
        let r = st.rss.lock().await;
        r.fetch(&feed).await
    };

    match items {
        Ok(items) => {
            let (fresh, plan) = {
                let mut r = st.rss.lock().await;
                let Some(f) = r.get_mut(id) else { return Ok(0) };
                let fresh = rss::mark_checked(f, &items, None);
                let plan = auto_queue_plan(&r, id, allow_auto);
                let _ = r.save();
                (fresh, plan)
            };
            if let Some(plan) = plan {
                let mut dir = resolve_save_dir(&plan.categories, plan.category.as_deref(), &st.download_dir);
                if let Err(e) = std::fs::create_dir_all(&dir) {
                    tracing::warn!("创建分类目录 {} 失败，回退默认目录: {e:#}", dir.display());
                    dir = st.download_dir.clone();
                }
                let mut queued = 0;
                for item in fresh {
                    if let Some(link) = item.link {
                        let opts = AddTorrentOptions {
                            paused: plan.paused,
                            overwrite: true,
                            output_folder: Some(dir.to_string_lossy().into_owned()),
                            ..Default::default()
                        };
                        match st
                            .api
                            .api_add_torrent(AddTorrent::from_url(link), Some(opts))
                            .await
                        {
                            Ok(_) => {
                                queued += 1;
                                tracing::info!(feed = id, title = %item.title, "订阅自动入队");
                            }
                            Err(e) => tracing::warn!(feed = id, "自动入队失败: {e:#}"),
                        }
                    }
                }
                Ok(queued)
            } else {
                Ok(0)
            }
        }
        Err(e) => {
            let mut r = st.rss.lock().await;
            if let Some(f) = r.get_mut(id) {
                f.last_error = Some(format!("{e:#}"));
                f.last_checked = Some(now_secs());
            }
            let _ = r.save();
            Err(e)
        }
    }
}

// MARK: - main

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let filter = tracing_subscriber::EnvFilter::try_from_default_env()
        .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info"));
    tracing_subscriber::fmt()
        .with_env_filter(filter)
        .with_target(false)
        .init();

    let home = std::env::var("HOME").context("HOME 未设置")?;
    let state_dir = PathBuf::from(&home).join("Library/Application Support/btui");
    let download_dir = std::env::var("BTENGINE_DOWNLOAD_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from(&home).join("Downloads"));
    std::fs::create_dir_all(&state_dir)?;
    std::fs::create_dir_all(&download_dir)?;
    // librqbit 的 DHT 持久化目录默认在 Caches 下，不存在时每分钟报错。
    let dht_cache_dir = PathBuf::from(&home).join("Library/Caches/com.rqbit.dht");
    if let Err(e) = std::fs::create_dir_all(&dht_cache_dir) {
        tracing::warn!("创建 DHT 缓存目录失败 {}: {e:#}", dht_cache_dir.display());
    }

    let port: u16 = std::env::var("BTENGINE_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(8765);
    let listen_port: u16 = std::env::var("BTENGINE_LISTEN_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(35402);
    let peer_limit: usize = std::env::var("BTENGINE_PEER_LIMIT")
        .ok()
        .and_then(|p| p.parse().ok())
        .filter(|p| *p > 0)
        .unwrap_or(20);
    // librqbit 没有 libtorrent 的上传槽/choking，默认会给每个 peer 发 Unchoke，
    // 容易把上行打满拖慢下载。用全局上载限速近似 qB 的行为；0 表示不限速。
    let upload_limit_kbps: u32 = std::env::var("BTENGINE_UPLOAD_LIMIT_KBPS")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(1024);
    let upload_limit = NonZeroU32::new(upload_limit_kbps.saturating_mul(1024));

    // 种子文件里常常只有 udp:// tracker，某些网络会封 UDP。
    // 这里补一组 TCP 上的 HTTP/HTTPS tracker：前 4 个是旧默认，其余来自 qB 的 AdditionalTrackers。
    let default_trackers = [
        "http://1337.abcvg.info:80/announce",
        "http://bt.okmp3.ru:2710/announce",
        "http://nyaa.tracker.wf:7777/announce",
        "http://p2p.0g.cx:6969/announce",
        "http://share.camoe.cn:8080/announce",
        "http://t.acg.rip:6699/announce",
        "http://t.nyaatracker.com:80/announce",
        "http://torrentsmd.com:8080/announce",
        "http://tr.cili001.com:8070/announce",
        "http://tracker.bt4g.com:2095/announce",
        "http://tracker.files.fm:6969/announce",
        "http://tracker.gbitt.info:80/announce",
        "http://tracker.ipv6tracker.ru:80/announce",
        "http://tracker.k.vu:6969/announce",
        "http://tracker.mywaifu.best:6969/announce",
        "http://tracker.peckservers.com:9000/announce",
        "http://tracker.renfei.net:8080/announce",
        "http://tracker.skyts.net:6969/announce",
        "http://tracker.tfile.co:80/announce",
        "http://v6-tracker.0g.cx:6969/announce",
        "http://vps-dd0a0715.vps.ovh.net:6969/announce",
        "http://www.all4nothin.net:80/announce.php",
        "http://www.wareztorrent.com:80/announce",
        "https://1337.abcvg.info:443/announce",
        "https://opentracker.i2p.rocks:443/announce",
        "https://tr.burnabyhighstar.com:443/announce",
        "https://tracker.foreverpirates.co:443/announce",
        "https://tracker.gbitt.info:443/announce",
        "https://tracker.jiesen.life:8443/announce",
        "https://tracker.kuroy.me:443/announce",
        "https://tracker.lilithraws.cf:443/announce",
        "https://tracker.loligirl.cn:443/announce",
        "https://tracker.tamersunion.org:443/announce",
        "https://tracker1.520.jp:443/announce",
        "udp://9.rarbg.com:2810/announce",
        "udp://aarsen.me:6969/announce",
        "udp://acxx.de:6969/announce",
        "udp://aegir.sexy:6969/announce",
        "udp://astrr.ru:6969/announce",
        "udp://bedro.cloud:6969/announce",
        "udp://bt1.archive.org:6969/announce",
        "udp://epider.me:6969/announce",
        "udp://exodus.desync.com:6969/announce",
        "udp://fe.dealclub.de:6969/announce",
        "udp://htz3.noho.st:6969/announce",
        "udp://ipv6.tracker.monitorit4.me:6969/announce",
        "udp://linfan.moe:6969/announce",
        "udp://mail.artixlinux.org:6969/announce",
        "udp://moonburrow.club:6969/announce",
        "udp://movies.zsw.ca:6969/announce",
        "udp://open.demonii.com:1337/announce",
        "udp://open.dstud.io:6969/announce",
        "udp://open.stealth.si:80/announce",
        "udp://open.tracker.cl:1337/announce",
        "udp://open.tracker.ink:6969/announce",
        "udp://opentor.org:2710/announce",
        "udp://opentracker.i2p.rocks:6969/announce",
        "udp://opentracker.io:6969/announce",
        "udp://p4p.arenabg.com:1337/announce",
        "udp://private.anonseed.com:6969/announce",
        "udp://retracker.hotplug.ru:2710/announce",
        "udp://retracker01-msk-virt.corbina.net:80/announce",
        "udp://run.publictracker.xyz:6969/announce",
        "udp://sanincode.com:6969/announce",
        "udp://static.54.161.216.95.clients.your-server.de:6969/announce",
        "udp://t.133335.xyz:6969/announce",
        "udp://thagoat.rocks:6969/announce",
        "udp://thetracker.org:80/announce",
        "udp://thinking.duckdns.org:6969/announce",
        "udp://thouvenin.cloud:6969/announce",
        "udp://torrents.artixlinux.org:6969/announce",
        "udp://tracker-udp.gbitt.info:80/announce",
        "udp://tracker.4.babico.name.tr:3131/announce",
        "udp://tracker.altrosky.nl:6969/announce",
        "udp://tracker.artixlinux.org:6969/announce",
        "udp://tracker.auctor.tv:6969/announce",
        "udp://tracker.birkenwald.de:6969/announce",
        "udp://tracker.bitsearch.to:1337/announce",
        "udp://tracker.cyberia.is:6969/announce",
        "udp://tracker.dler.com:6969/announce",
        "udp://tracker.doko.moe:6969/announce",
        "udp://tracker.farted.net:6969/announce",
        "udp://tracker.jonaslsa.com:6969/announce",
        "udp://tracker.leech.ie:1337/announce",
        "udp://tracker.moeking.me:6969/announce",
        "udp://tracker.monitorit4.me:6969/announce",
        "udp://tracker.openbittorrent.com:6969/announce",
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://tracker.pimpmyworld.to:6969/announce",
        "udp://tracker.skyts.net:6969/announce",
        "udp://tracker.srv00.com:6969/announce",
        "udp://tracker.theoks.net:6969/announce",
        "udp://tracker.tiny-vps.com:6969/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://tracker1.bt.moack.co.kr:80/announce",
        "udp://tracker2.dler.com:80/announce",
        "udp://u4.trakx.crim.ist:1337/announce",
        "udp://u6.trakx.crim.ist:1337/announce",
        "udp://uploads.gamecoast.net:6969/announce",
        "udp://v1046920.hosted-by-vdsina.ru:6969/announce",
        "udp://wepzone.net:6969/announce",
        "ws://hub.bugout.link:80/announce",
        "wss://tracker.openwebtorrent.com:443/announce",
        "https://tracker.opentrackr.org:1337/announce",
        "https://tracker.torrent.eu.org:443/announce",
        "http://tracker.openbittorrent.com:80/announce",
        "https://explodie.org:6969/announce",
        "udp://tracker.qu.ax:6969/announce",
        "udp://tracker.bittor.pw:1337/announce",
        "udp://tracker.startwork.cv:1337/announce",
        "udp://tracker.corpscorp.online:80/announce",
        "udp://tracker2.dler.org:80/announce",
        "http://tracker.dler.com:6969/announce",
        "udp://tracker.dler.org:6969/announce",
        "udp://explodie.org:6969/announce",
        "udp://tracker.t-rb.org:6969/announce",
        "udp://tracker.ixuexi.click:6969/announce",
        "udp://tracker.edkj.club:6969/announce",
        "https://tracker.aburaya.live:443/announce",
    ];
    let tracker_env = std::env::var("BTENGINE_TRACKERS").ok();
    let tracker_list: Vec<String> = match &tracker_env {
        Some(v) => v.split(',').map(|s| s.trim().to_owned()).filter(|s| !s.is_empty()).collect(),
        None => default_trackers.iter().map(|s| (*s).to_owned()).collect(),
    };

    let mut opts = SessionOptions::default();
    opts.fastresume = true;
    opts.peer_limit = Some(peer_limit);
    opts.ratelimits.upload_bps = upload_limit;
    opts.listen = Some(ListenerOptions {
        mode: ListenerMode::TcpOnly,
        listen_addr: SocketAddr::from((Ipv6Addr::UNSPECIFIED, listen_port)),
        announce_port: Some(listen_port),
        ..Default::default()
    });
    for t in &tracker_list {
        if let Ok(u) = t.parse() {
            opts.trackers.insert(u);
        }
    }
    // 沙盒/受限网络里 UDP 会被封，DHT 只会一直报 bootstrap 失败，允许关掉。
    if std::env::var("BTENGINE_NO_DHT").as_deref() == Ok("1") {
        opts.dht = None;
    }
    opts.persistence = Some(SessionPersistenceConfig::Json {
        folder: Some(state_dir.join("session")),
    });
    let session = Session::new_with_opts(download_dir.clone(), opts).await?;
    let api = Arc::new(Api::new(session, None::<UnboundedSender<String>>));

    tracing::info!(
        ?download_dir,
        ?state_dir,
        port,
        listen_port,
        peer_limit,
        upload_limit_kbps,
        "btengined 启动"
    );

    let rss_state = rss::RssState::load(
        rss::feeds_path(&state_dir),
        state_dir.join("categories.json"),
    );

    let state = AppState {
        api,
        rss: Arc::new(AsyncMutex::new(rss_state)),
        download_dir,
        seen_at: Arc::new(Mutex::new(HashMap::new())),
    };

    // 后台订阅巡检：每 30 秒看一遍哪些订阅到点了。
    {
        let st = state.clone();
        tokio::spawn(async move {
            loop {
                tokio::time::sleep(std::time::Duration::from_secs(30)).await;
                let due: Vec<rss::Feed> = {
                    let r = st.rss.lock().await;
                    let now = now_secs();
                    r.feeds
                        .iter()
                        .filter(|f| rss::is_due(f, now))
                        .cloned()
                        .collect()
                };
                for feed in due {
                    if let Err(e) = refresh_one(&st, feed.id, true).await {
                        tracing::warn!(id = feed.id, "订阅刷新失败: {e:#}");
                    }
                }
            }
        });
    }

    let app = Router::new()
        .route("/health", get(health))
        .route("/torrents", get(list_torrents).post(add_torrent))
        .route("/torrents/{id}/files", get(torrent_files).post(set_torrent_files))
        .route("/torrents/{id}/pause", post(pause_torrent))
        .route("/torrents/{id}/start", post(start_torrent))
        .route("/torrents/{id}", axum::routing::delete(delete_torrent))
        .route("/session", get(session_stats))
        .route("/feeds", get(list_feeds).post(create_feed))
        .route("/feeds/{id}", axum::routing::delete(delete_feed))
        .route("/feeds/{id}/refresh", post(refresh_feed))
        .route("/feeds/{id}/items", get(feed_items))
        .route("/feeds/{id}/rule", post(update_rule))
        .route("/feeds/{id}/download", post(download_item))
        .route("/categories", get(list_categories).post(create_category))
        .route("/categories/{name}", axum::routing::delete(delete_category))
        .with_state(state);

    let addr = format!("127.0.0.1:{port}");
    let listener = tokio::net::TcpListener::bind(&addr).await?;
    tracing::info!("监听 http://{addr}");

    axum::serve(listener, app)
        .with_graceful_shutdown(async {
            let _ = tokio::signal::ctrl_c().await;
        })
        .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolve_save_dir_uses_category_path() {
        let cats = vec![rss::Category {
            name: "Anime".into(),
            save_path: "/Volumes/Media/Anime".into(),
        }];
        let out = resolve_save_dir(&cats, Some("Anime"), &PathBuf::from("/tmp/default"));
        assert_eq!(out, PathBuf::from("/Volumes/Media/Anime"));
    }

    #[test]
    fn resolve_save_dir_falls_back_for_missing_or_unknown_category() {
        let cats = vec![rss::Category {
            name: "Anime".into(),
            save_path: "/Volumes/Media/Anime".into(),
        }];
        let default = PathBuf::from("/tmp/default");
        assert_eq!(resolve_save_dir(&cats, None, &default), default);
        assert_eq!(resolve_save_dir(&cats, Some("Gone"), &default), default);
    }

    fn test_state(feeds: Vec<rss::Feed>, categories: Vec<rss::Category>) -> rss::RssState {
        let dir = std::env::temp_dir().join(format!(
            "btui-main-test-{}-{}",
            std::process::id(),
            now_secs()
        ));
        let mut state = rss::RssState::load(dir.join("feeds.json"), dir.join("categories.json"));
        state.feeds = feeds;
        state.categories = categories;
        state
    }

    fn test_feed(rule: rss::FeedRule) -> rss::Feed {
        rss::Feed {
            id: 1,
            url: "http://example.invalid/feed".into(),
            name: "test".into(),
            interval_secs: 900,
            last_checked: None,
            last_error: None,
            rule,
            seen: Vec::new(),
        }
    }

    #[test]
    fn auto_queue_plan_reads_latest_rule_not_prefetch_snapshot() {
        let rule = rss::FeedRule {
            auto_download: true,
            category: Some("Anime".into()),
            ..Default::default()
        };
        let mut state = test_state(vec![test_feed(rule)], Vec::new());
        // 模拟抓取期间用户关闭自动下载：计划必须读到最新状态。
        state.feeds[0].rule.auto_download = false;
        assert!(auto_queue_plan(&state, 1, true).is_none());

        state.feeds[0].rule.auto_download = true;
        let plan = auto_queue_plan(&state, 1, true).expect("auto queue should be enabled");
        assert_eq!(plan.category.as_deref(), Some("Anime"));
        assert!(plan.categories.is_empty());
    }

    #[test]
    fn auto_queue_plan_respects_deleted_category() {
        let rule = rss::FeedRule {
            auto_download: true,
            category: Some("Anime".into()),
            ..Default::default()
        };
        let cat = rss::Category {
            name: "Anime".into(),
            save_path: "/tmp/anime".into(),
        };
        let mut state = test_state(vec![test_feed(rule)], vec![cat]);
        let plan = auto_queue_plan(&state, 1, true).unwrap();
        assert_eq!(plan.categories.len(), 1);
        // 抓取期间分类被删掉。
        state.categories.clear();
        let plan = auto_queue_plan(&state, 1, true).unwrap();
        let default = PathBuf::from("/tmp/default");
        assert_eq!(
            resolve_save_dir(&plan.categories, plan.category.as_deref(), &default),
            default
        );
    }
}
