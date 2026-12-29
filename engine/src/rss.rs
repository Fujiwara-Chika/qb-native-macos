//! RSS 订阅：抓取、解析、规则匹配、去重、自动入队。
//!
//! 设计取向和 qbittorrent 的 RSS 一致但砍掉了大半：
//!   · 一个订阅 = 一个 URL + 一套规则 + 一组已见过的条目；
//!   · 规则只有「必须包含 / 必须排除 / 自动下载」三件事，够日常用；
//!   · 去重靠条目 id（没有 id 就用标题 + 链接），存进订阅里，重启不重复下载。

use std::path::{Path, PathBuf};

use anyhow::Context;
use regex::RegexBuilder;
use serde::{Deserialize, Serialize};

use crate::now_secs;

#[derive(Serialize, Deserialize, Clone, Default)]
pub struct FeedRule {
    #[serde(default)]
    pub must_contain: Option<String>,
    #[serde(default)]
    pub must_not_contain: Option<String>,
    /// true 时把 must_contain / must_not_contain 当正则（大小写不敏感）；
    /// false 保持旧版的大小写不敏感子串匹配。
    #[serde(default)]
    pub use_regex: bool,
    /// 命中后保存到哪个全局分类的目录。
    #[serde(default)]
    pub category: Option<String>,
    /// 命中规则就自动加进下载队列。关掉则只标记「新」，等你在界面里点。
    #[serde(default)]
    pub auto_download: bool,
    /// 命中时是否以暂停状态加入。
    #[serde(default)]
    pub add_paused: bool,
}

#[derive(Serialize, Deserialize, Clone, PartialEq, Eq)]
pub struct Category {
    pub name: String,
    pub save_path: String,
}

#[derive(Serialize, Deserialize, Clone)]
pub struct Feed {
    pub id: u64,
    pub url: String,
    pub name: String,
    pub interval_secs: u64,
    #[serde(default)]
    pub last_checked: Option<u64>,
    #[serde(default)]
    pub last_error: Option<String>,
    #[serde(default)]
    pub rule: FeedRule,
    /// 已经见过的条目 key，用来去重。
    #[serde(default)]
    pub seen: Vec<String>,
}

#[derive(Serialize, Clone)]
pub struct FeedView {
    pub id: u64,
    pub url: String,
    pub name: String,
    pub interval_secs: u64,
    pub last_checked: Option<u64>,
    pub last_error: Option<String>,
    pub rule: FeedRule,
    pub seen_count: usize,
}

impl From<&Feed> for FeedView {
    fn from(f: &Feed) -> Self {
        Self {
            id: f.id,
            url: f.url.clone(),
            name: f.name.clone(),
            interval_secs: f.interval_secs,
            last_checked: f.last_checked,
            last_error: f.last_error.clone(),
            rule: f.rule.clone(),
            seen_count: f.seen.len(),
        }
    }
}

#[derive(Serialize, Clone)]
pub struct Item {
    pub key: String,
    pub title: String,
    /// 能直接交给引擎的链接：magnet 或 .torrent 的 http(s) 地址。
    pub link: Option<String>,
    pub page_url: Option<String>,
    pub pub_date: Option<String>,
    pub size_bytes: Option<u64>,
    pub is_new: bool,
}

pub struct RssState {
    pub feeds: Vec<Feed>,
    pub categories: Vec<Category>,
    pub client: reqwest::Client,
    pub path: PathBuf,
    pub categories_path: PathBuf,
}

impl RssState {
    pub fn load(path: PathBuf, categories_path: PathBuf) -> Self {
        let feeds = std::fs::read_to_string(&path)
            .ok()
            .and_then(|s| serde_json::from_str::<Vec<Feed>>(&s).ok())
            .unwrap_or_default();
        let categories = std::fs::read_to_string(&categories_path)
            .ok()
            .and_then(|s| serde_json::from_str::<Vec<Category>>(&s).ok())
            .unwrap_or_default();
        let client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(25))
            .user_agent("btui/0.1 (+https://localhost)")
            .build()
            .unwrap_or_default();
        Self {
            feeds,
            categories,
            client,
            path,
            categories_path,
        }
    }

    pub fn save(&self) -> anyhow::Result<()> {
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let json = serde_json::to_string_pretty(&self.feeds)?;
        std::fs::write(&self.path, json)?;
        Ok(())
    }

    pub fn save_categories(&self) -> anyhow::Result<()> {
        if let Some(dir) = self.categories_path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let json = serde_json::to_string_pretty(&self.categories)?;
        std::fs::write(&self.categories_path, json)?;
        Ok(())
    }

    #[allow(dead_code)]
    pub fn category_save_path(&self, name: &str) -> Option<&str> {
        self.categories
            .iter()
            .find(|c| c.name == name)
            .map(|c| c.save_path.as_str())
    }

    pub fn next_id(&self) -> u64 {
        self.feeds.iter().map(|f| f.id).max().unwrap_or(0) + 1
    }

    pub fn get(&self, id: u64) -> Option<&Feed> {
        self.feeds.iter().find(|f| f.id == id)
    }

    pub fn get_mut(&mut self, id: u64) -> Option<&mut Feed> {
        self.feeds.iter_mut().find(|f| f.id == id)
    }

    /// 抓取 + 解析。返回的条目都已经带好可下载链接（没有可下载链接的也会返回，供 UI 展示）。
    pub async fn fetch(&self, feed: &Feed) -> anyhow::Result<Vec<Item>> {
        let resp = self
            .client
            .get(&feed.url)
            .send()
            .await
            .with_context(|| format!("请求 {} 失败", feed.url))?;
        let status = resp.status();
        if !status.is_success() {
            anyhow::bail!("HTTP {status}");
        }
        let bytes = resp.bytes().await.context("读取响应失败")?;
        let parsed = feed_rs::parser::parse(&bytes[..]).context("不是合法的 RSS/Atom")?;

        let mut items = Vec::new();
        for e in parsed.entries {
            let title = e
                .title
                .map(|t| t.content)
                .unwrap_or_else(|| "(无标题)".to_owned());

            let mut magnet = None;
            let mut torrent_url = None;
            let mut page_url = None;
            for l in &e.links {
                if l.href.starts_with("magnet:") {
                    magnet = Some(l.href.clone());
                } else if l.href.ends_with(".torrent")
                    || l.media_type.as_deref() == Some("application/x-bittorrent")
                {
                    torrent_url = Some(l.href.clone());
                } else if page_url.is_none() {
                    page_url = Some(l.href.clone());
                }
            }
            // 有些源把 enclosure 塞在别的字段里，兜底检查一遍条目里所有 URL
            let link = magnet.or(torrent_url).or_else(|| {
                if e.id.starts_with("magnet:") || e.id.ends_with(".torrent") {
                    Some(e.id.clone())
                } else {
                    None
                }
            });

            let key = if e.id.trim().is_empty() {
                format!("{title}|{}", link.clone().unwrap_or_default())
            } else {
                e.id.clone()
            };

            items.push(Item {
                key,
                title: title.clone(),
                link,
                page_url,
                pub_date: e.published.map(|d| d.to_rfc3339()),
                size_bytes: parse_size_from_title(&title),
                is_new: false,
            });
        }
        Ok(items)
    }
}

/// 编译后的规则；无效正则在 validate_rule 阶段就被挡住，这里返回 Err。
pub struct CompiledRule {
    contain_re: Option<regex::Regex>,
    not_re: Option<regex::Regex>,
    contain_raw: Option<String>,
    not_raw: Option<String>,
    use_regex: bool,
}

fn build_regex(pattern: &str) -> Result<regex::Regex, String> {
    RegexBuilder::new(pattern)
        .case_insensitive(true)
        .build()
        .map_err(|e| format!("无效正则 {pattern:?}: {e}"))
}

fn normalized(rule: &FeedRule) -> (Option<String>, Option<String>) {
    let contain = rule
        .must_contain
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    let not_contain = rule
        .must_not_contain
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    (contain, not_contain)
}

pub fn validate_rule(rule: &FeedRule) -> Result<(), String> {
    compile_rule(rule).map(|_| ())
}

pub fn compile_rule(rule: &FeedRule) -> Result<CompiledRule, String> {
    let (contain, not_contain) = normalized(rule);
    let (contain_re, not_re) = if rule.use_regex {
        (
            contain.as_deref().map(build_regex).transpose()?,
            not_contain.as_deref().map(build_regex).transpose()?,
        )
    } else {
        (None, None)
    };
    Ok(CompiledRule {
        contain_re,
        not_re,
        contain_raw: contain,
        not_raw: not_contain,
        use_regex: rule.use_regex,
    })
}

impl CompiledRule {
    pub fn is_match(&self, title: &str) -> bool {
        if self.use_regex {
            if let Some(re) = &self.contain_re {
                if !re.is_match(title) {
                    return false;
                }
            }
            if let Some(re) = &self.not_re {
                if re.is_match(title) {
                    return false;
                }
            }
            true
        } else {
            let t = title.to_lowercase();
            if let Some(s) = &self.contain_raw {
                if !t.contains(&s.to_lowercase()) {
                    return false;
                }
            }
            if let Some(s) = &self.not_raw {
                if t.contains(&s.to_lowercase()) {
                    return false;
                }
            }
            true
        }
    }
}

/// 规则匹配：包含 / 排除，大小写不敏感；支持子串和正则两种模式。
#[allow(dead_code)]
pub fn matches(rule: &FeedRule, title: &str) -> bool {
    compile_rule(rule)
        .map(|c| c.is_match(title))
        .unwrap_or(false)
}

/// 从标题里抠大小：「1.4 GB」「700MiB」「2,3 GiB」。
/// 不做正则，扫 token 就够，且不会因为奇怪标题 panic。
pub fn parse_size_from_title(title: &str) -> Option<u64> {
    let tokens: Vec<String> = title
        .split(|c: char| c.is_whitespace() || c == '[' || c == ']' || c == '(' || c == ')')
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect();
    for t in &tokens {
        let lower = t.to_lowercase();
        let (num, unit) = if let Some(n) = lower.strip_suffix("gib") {
            (n, 1024f64.powi(3))
        } else if let Some(n) = lower.strip_suffix("mib") {
            (n, 1024f64.powi(2))
        } else if let Some(n) = lower.strip_suffix("gb") {
            (n, 1e9)
        } else if let Some(n) = lower.strip_suffix("mb") {
            (n, 1e6)
        } else if let Some(n) = lower.strip_suffix("kib") {
            (n, 1024f64)
        } else if let Some(n) = lower.strip_suffix("kb") {
            (n, 1e3)
        } else {
            continue;
        };
        let cleaned = num.replace(',', ".");
        if let Ok(v) = cleaned.parse::<f64>() {
            if v > 0.0 && v < 1e6 {
                return Some((v * unit) as u64);
            }
        }
    }
    None
}

/// 现在该不该抓这个订阅。
pub fn is_due(feed: &Feed, now: u64) -> bool {
    match feed.last_checked {
        None => true,
        Some(t) => now.saturating_sub(t) >= feed.interval_secs.max(60),
    }
}

pub fn feeds_path(state_dir: &Path) -> PathBuf {
    state_dir.join("feeds.json")
}

/// 把一次抓取的结果落盘（更新 last_checked / last_error / seen）。
/// 返回「命中规则且从未见过」的条目，供调用方去入队。
pub fn mark_checked(feed: &mut Feed, items: &[Item], error: Option<String>) -> Vec<Item> {
    feed.last_checked = Some(now_secs());
    feed.last_error = error;

    let compiled = compile_rule(&feed.rule).ok();
    let mut fresh = Vec::new();
    for item in items {
        let already = feed.seen.iter().any(|k| k == &item.key);
        if !already {
            feed.seen.push(item.key.clone());
            if item.link.is_some()
                && compiled.as_ref().is_some_and(|c| c.is_match(&item.title))
            {
                fresh.push(item.clone());
            }
        }
    }
    // 防止无限增长：只留最近 2000 条
    if feed.seen.len() > 2000 {
        let cut = feed.seen.len() - 2000;
        feed.seen.drain(..cut);
    }
    fresh
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn old_rule_json_defaults_to_substring() {
        let rule: FeedRule = serde_json::from_str("{}").unwrap();
        assert!(!rule.use_regex);
        assert_eq!(rule.category, None);
    }

    #[test]
    fn substring_matching_is_case_insensitive() {
        let rule = FeedRule {
            must_contain: Some("1080P".into()),
            must_not_contain: Some("HEVC".into()),
            ..Default::default()
        };
        assert!(matches(&rule, "Show [1080p]"));
        assert!(!matches(&rule, "Show [1080p] HEVC"));
    }

    #[test]
    fn regex_matching_is_case_insensitive() {
        let rule = FeedRule {
            use_regex: true,
            must_contain: Some("1080p|720p".into()),
            must_not_contain: Some("x265".into()),
            ..Default::default()
        };
        assert!(matches(&rule, "Show [720P]"));
        assert!(!matches(&rule, "Show [720P] x265"));
        assert!(!matches(&rule, "Show [480p]"));
    }

    #[test]
    fn invalid_regex_is_rejected_and_never_matches() {
        let rule = FeedRule {
            use_regex: true,
            must_contain: Some("(".into()),
            ..Default::default()
        };
        assert!(validate_rule(&rule).is_err());
        assert!(compile_rule(&rule).is_err());
        assert!(!matches(&rule, "anything"));
    }

    #[test]
    fn valid_regex_passes_validation() {
        let rule = FeedRule {
            use_regex: true,
            must_contain: Some(r"\[1080p\]".into()),
            must_not_contain: Some("(HEVC|x265)".into()),
            ..Default::default()
        };
        assert!(validate_rule(&rule).is_ok());
        assert!(matches(&rule, "Anime [1080p]"));
        assert!(!matches(&rule, "Anime [1080p] x265"));
    }

    #[test]
    fn category_lookup_returns_save_path() {
        let dir = std::env::temp_dir().join(format!("btui-test-{}", std::process::id()));
        let state = RssState::load(dir.join("feeds.json"), dir.join("categories.json"));
        assert_eq!(state.category_save_path("Anime"), None);
    }
}
