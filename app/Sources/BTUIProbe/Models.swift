import Foundation
import SwiftUI

enum TorrentStatus: String, CaseIterable, Identifiable {
    case downloading
    case stalled
    case seeding
    case paused
    case checking
    case error

    var id: String { rawValue }

    var title: String {
        switch self {
        case .downloading: return "下载"
        case .stalled: return "等待中"
        case .seeding: return "做种"
        case .paused: return "已停止"
        case .checking: return "校验"
        case .error: return "错误"
        }
    }

    var tint: Color {
        switch self {
        case .downloading: return .accentColor
        case .stalled: return .secondary
        case .seeding: return .green
        case .paused: return .secondary
        case .checking: return .orange
        case .error: return .red
        }
    }

    var nsTint: NSColor {
        switch self {
        case .downloading: return .controlAccentColor
        case .stalled: return .secondaryLabelColor
        case .seeding: return .systemGreen
        case .paused: return .secondaryLabelColor
        case .checking: return .systemOrange
        case .error: return .systemRed
        }
    }
}

struct Torrent: Identifiable, Equatable {
    let id: Int64
    var name: String
    var size: Int64
    var progress: Double
    var status: TorrentStatus
    var seeds: Int
    var peers: Int
    var downRate: Double
    var upRate: Double
    var uploaded: Double
    var category: String
    var tags: [String]
    var addedAt: Date
    var savePath: String = ""
    var infoHash: String = ""
    var availability: Double? = nil
    var totalSeeds: Int? = nil
    var totalPeers: Int? = nil

    var eta: TimeInterval? {
        guard status == .downloading, downRate > 0 else { return nil }
        let remaining = Double(size) * (1 - progress)
        return remaining / downRate
    }

    var ratio: Double {
        guard size > 0 else { return 0 }
        return uploaded / Double(size)
    }
}

enum SidebarFilter: Hashable, Identifiable {
    case all
    case downloading
    case seeding
    case completed
    case running
    case stopped
    case active
    case inactive
    case stalled
    case stalledUploading
    case stalledDownloading
    case checking
    case moving
    case error
    case category(String)
    case tag(String)

    static let statusFilters: [SidebarFilter] = [
        .all, .downloading, .seeding, .completed, .running, .stopped,
        .active, .inactive, .stalled, .stalledUploading, .stalledDownloading,
        .checking, .moving, .error
    ]

    var id: String { key }

    var key: String {
        switch self {
        case .all: return "all"
        case .downloading: return "downloading"
        case .seeding: return "seeding"
        case .completed: return "completed"
        case .running: return "running"
        case .stopped: return "stopped"
        case .active: return "active"
        case .inactive: return "inactive"
        case .stalled: return "stalled"
        case .stalledUploading: return "stalled_uploading"
        case .stalledDownloading: return "stalled_downloading"
        case .checking: return "checking"
        case .moving: return "moving"
        case .error: return "error"
        case .category(let c): return "cat:\(c)"
        case .tag(let t): return "tag:\(t)"
        }
    }

    var title: String {
        switch self {
        case .all: return "全部"
        case .downloading: return "下载"
        case .seeding: return "做种"
        case .completed: return "已完成"
        case .running: return "运行中"
        case .stopped: return "已停止"
        case .active: return "活动"
        case .inactive: return "不活跃"
        case .stalled: return "等待"
        case .stalledUploading: return "等待做种"
        case .stalledDownloading: return "等待下载"
        case .checking: return "校验"
        case .moving: return "移动中"
        case .error: return "错误"
        case .category(let c): return c
        case .tag(let t): return t
        }
    }

    var symbol: String {
        switch self {
        case .all: return "tray.full"
        case .downloading: return "arrow.down.circle"
        case .seeding: return "arrow.up.circle"
        case .completed: return "checkmark.circle"
        case .running: return "play.circle"
        case .stopped: return "stop.circle"
        case .active: return "bolt.circle"
        case .inactive: return "moon"
        case .stalled: return "hourglass"
        case .stalledUploading: return "arrow.up.circle"
        case .stalledDownloading: return "arrow.down.circle"
        case .checking: return "checkmark.shield"
        case .moving: return "folder"
        case .error: return "exclamationmark.triangle"
        case .category: return "folder"
        case .tag: return "tag"
        }
    }
}

enum Fixtures {
    static let categories = ["影音", "软件", "游戏", "文档", "未分类"]
    static let tags = ["4K", "国配", "收藏", "追番", "待整理"]

    private static let shows = [
        "Sousou.no.Frieren", "Shingeki.no.Kyojin", "Vinland.Saga", "Dungeon.Meshi",
        "Kaiju.No.8", "Mushoku.Tensei", "Oshi.no.Ko", "Bocchi.the.Rock", "Jujutsu.Kaisen",
    ]
    private static let movieTitles = [
        "Oppenheimer.2023", "Dune.Part.Two.2024", "The.Substance.2024", "Anora.2024",
        "Poor.Things.2023", "Past.Lives.2023", "Perfect.Days.2023", "Flow.2024",
    ]
    private static let software = [
        "Adobe.Photoshop.2025.v26.1", "Final.Cut.Pro.11.0.1", "Logic.Pro.11.1",
        "Xcode.16.2.dmg", "Blender.4.3.2", "DaVinci.Resolve.Studio.19.1",
        "macOS.Sequoia.15.2.Installer", "JetBrains.Toolbox.2.5",
    ]
    private static let games = [
        "Elden.Ring.Shadow.of.the.Erdtree", "Black.Myth.Wukong", "Balatro", "Hades.II.Early.Access",
        "Cyberpunk.2077.Phantom.Liberty", "Stardew.Valley.1.6", "Hollow.Knight.Silksong",
    ]
    private static let docs = [
        "Rust.atomics.cheatsheet", "The.Rust.Programming.Language.2ed", "Designing.Data-Intensive.Applications",
        "Cormen.Intro.Algorithms.4ed", "macOS.Internals.Revised",
    ]
    private static let codecs = ["1080p", "2160p", "720p", "WEB-DL", "BluRay", "x265", "HEVC"]
    private static let groups = ["SubsPlease", "Lilith-Raws", "ANi", "EMBER", "Nyaa", "Private"]

    static func torrents(count: Int, seed: UInt64 = 42) -> [Torrent] {
        var rng = SeededRandom(seed: seed)
        var out: [Torrent] = []
        out.reserveCapacity(count)
        let now = Date()
        for i in 0..<count {
            let kind = rng.int(0..<10)
            let name: String
            var category = "未分类"
            switch kind {
            case 0, 1, 2, 3:
                name = "[\(rng.pick(groups))] \(rng.pick(shows)) - \(String(format: "%02d", rng.int(1..<25))) [\(rng.pick(codecs))].mkv"
                category = "影音"
            case 4, 5:
                name = "\(rng.pick(movieTitles)).\(rng.pick(codecs)).\(rng.pick(groups))"
                category = "影音"
            case 6, 7:
                name = "\(rng.pick(software)).\(rng.pick(["dmg", "pkg", "zip", "iso"]))"
                category = "软件"
            case 8:
                name = "\(rng.pick(games)).\(rng.pick(["dmg", "iso", "zip"]))"
                category = "游戏"
            default:
                name = "\(rng.pick(docs)).\(rng.pick(["pdf", "epub", "mobi", "djvu"]))"
                category = "文档"
            }

            let sizeGB = 0.4 + rng.double() * 24.0
            let size = Int64(sizeGB * 1024 * 1024 * 1024)

            let roll = rng.int(0..<100)
            let status: TorrentStatus
            let progress: Double
            // 3000 个种子里的分布要像真实用户的库：绝大多数在暂停/做种，
            // 真正在下载的只有个位数百分比——否则底部总量会变成几个 GB/s 的笑话。
            switch roll {
            case 0..<2: status = .downloading; progress = 0.02 + rng.double() * 0.9
            case 2..<8: status = .stalled; progress = 0.02 + rng.double() * 0.9
            case 8..<9: status = .checking; progress = 1.0
            case 9..<10: status = .error; progress = 0.1 + rng.double() * 0.5
            case 10..<55: status = .paused; progress = rng.double()
            default: status = .seeding; progress = 1.0
            }

            // 速率只挂在真正传输的状态上，而且服从长尾分布：
            // 少数种子吃满带宽，多数慢速爬行，聚合出来才是几十 MB/s 的量级。
            var downRate = 0.0
            var upRate = 0.0
            if status == .downloading, rng.int(0..<100) < 78 {
                let fast = rng.int(0..<100) < 12
                downRate = Double(fast ? rng.int(1_200..<4_000) : rng.int(30..<700)) * 1024
            }
            if status == .downloading, rng.int(0..<100) < 50 {
                upRate = Double(rng.int(10..<200)) * 1024
            } else if status == .seeding, rng.int(0..<100) < 3 {
                upRate = Double(rng.int(30..<400)) * 1024
            }

            var tagList: [String] = []
            for t in tags where rng.int(0..<100) < 18 { tagList.append(t) }

            let rawID = Int64(i) + 1
            let infoHash = (0..<5).map { chunk in
                String(format: "%08llx", UInt64(rawID) &* 0x9E3779B97F4A7C15 &+ UInt64(chunk) &* 0xBF58476D1CE4E5B9 & 0xFFFF_FFFF)
            }.joined()
            let availability: Double? = (status == .downloading || status == .seeding)
                ? Double(rng.int(10..<1200)) / 100.0
                : nil
            out.append(Torrent(
                id: rawID,
                name: name,
                size: size,
                progress: status == .seeding ? 1.0 : progress,
                status: status,
                seeds: rng.int(0..<180),
                peers: rng.int(0..<90),
                downRate: downRate,
                upRate: upRate,
                uploaded: Double(size) * rng.double() * 1.6,
                category: category,
                tags: tagList,
                addedAt: now.addingTimeInterval(-Double(rng.int(0..<86_400 * 60))),
                savePath: "~/Downloads/\(category)",
                infoHash: infoHash,
                availability: availability,
                totalSeeds: rng.int(10..<180),
                totalPeers: rng.int(5..<120))
            )
        }
        return out
    }
}
