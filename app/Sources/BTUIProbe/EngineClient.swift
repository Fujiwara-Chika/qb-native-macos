import Foundation

/// 引擎进程（btengined）的 HTTP 客户端。
///
/// 契约定义在 bt-engine/src/main.rs 顶部的 `TorrentView`。
/// 引擎绑在回环地址、不鉴权，所以这里只做「够用就好」的错误处理：
/// 连不上 = 演示模式，操作失败 = 状态栏提示。
struct EngineClient {
    let baseURL: URL
    private let session: URLSession

    init(baseURL: URL) {
        self.baseURL = baseURL
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.5
        cfg.timeoutIntervalForResource = 6
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg)
    }

    // MARK: 数据

    func health() async -> Bool {
        guard let url = URL(string: "health", relativeTo: baseURL) else { return false }
        do {
            let (data, resp) = try await session.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return obj?["ok"] as? Bool == true
        } catch {
            return false
        }
    }

    func list() async throws -> [EngineTorrent] {
        let data = try await get("torrents")
        return try JSONDecoder().decode(EngineListView.self, from: data).torrents
    }

    // MARK: 动作

    func add(magnet url: String) async throws {
        _ = try await post("torrents", body: ["url": url])
    }

    func add(torrentFile data: Data) async throws {
        _ = try await post("torrents", body: ["torrent_base64": data.base64EncodedString()])
    }

    func pause(id: Int64) async throws {
        _ = try await post("torrents/\(id)/pause", body: [:])
    }

    func resume(id: Int64) async throws {
        _ = try await post("torrents/\(id)/start", body: [:])
    }

    func remove(id: Int64, deleteFiles: Bool) async throws {
        _ = try await request(
            path: "torrents/\(id)?delete_files=\(deleteFiles ? "true" : "false")",
            method: "DELETE"
        )
    }

    // MARK: 文件选择

    func files(id: Int64) async throws -> EngineFileList {
        let data = try await get("torrents/\(id)/files")
        return try Self.decoder.decode(EngineFileList.self, from: data)
    }

    func setFiles(id: Int64, included: [Int]) async throws {
        _ = try await post("torrents/\(id)/files", body: ["included": included])
    }

    // MARK: RSS

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    func feeds() async throws -> [EngineFeed] {
        let data = try await get("feeds")
        return try Self.decoder.decode([EngineFeed].self, from: data)
    }

    func createFeed(url: String, name: String?, mustContain: String?, mustNotContain: String?, useRegex: Bool, category: String?, autoDownload: Bool) async throws -> EngineFeed {
        var body: [String: Any] = [
            "url": url,
            "use_regex": useRegex,
            "auto_download": autoDownload,
        ]
        if let name, !name.isEmpty { body["name"] = name }
        if let mustContain, !mustContain.isEmpty { body["must_contain"] = mustContain }
        if let mustNotContain, !mustNotContain.isEmpty { body["must_not_contain"] = mustNotContain }
        if let category, !category.isEmpty { body["category"] = category }
        let data = try await post("feeds", body: body)
        struct Wrap: Decodable { let feed: EngineFeed }
        return try Self.decoder.decode(Wrap.self, from: data).feed
    }

    func deleteFeed(id: UInt64) async throws {
        _ = try await request(path: "feeds/\(id)", method: "DELETE")
    }

    func refreshFeed(id: UInt64) async throws -> Int {
        let data = try await post("feeds/\(id)/refresh", body: [:])
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return obj?["queued"] as? Int ?? 0
    }

    func feedItems(id: UInt64) async throws -> [EngineItem] {
        let data = try await get("feeds/\(id)/items")
        struct Wrap: Decodable { let items: [EngineItem] }
        return try Self.decoder.decode(Wrap.self, from: data).items
    }

    func setFeedRule(id: UInt64, mustContain: String, mustNotContain: String, useRegex: Bool, category: String?, autoDownload: Bool) async throws {
        _ = try await post("feeds/\(id)/rule", body: [
            "must_contain": mustContain,
            "must_not_contain": mustNotContain,
            "use_regex": useRegex,
            "category": category ?? "",
            "auto_download": autoDownload,
        ])
    }

    func download(feedId: UInt64, link: String) async throws {
        _ = try await post("feeds/\(feedId)/download", body: ["link": link])
    }

    // MARK: 分类

    func categories() async throws -> [EngineCategory] {
        let data = try await get("categories")
        return try Self.decoder.decode([EngineCategory].self, from: data)
    }

    func createCategory(name: String, savePath: String) async throws -> EngineCategory {
        let data = try await post("categories", body: ["name": name, "save_path": savePath])
        struct Wrap: Decodable { let category: EngineCategory }
        return try Self.decoder.decode(Wrap.self, from: data).category
    }

    func deleteCategory(name: String) async throws {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
        _ = try await request(path: "categories/\(encoded)", method: "DELETE")
    }

    // MARK: HTTP 小工具

    private func url(_ path: String) -> URL {
        URL(string: path, relativeTo: baseURL) ?? baseURL
    }

    private func get(_ path: String) async throws -> Data {
        let (data, resp) = try await session.data(from: url(path))
        try check(resp, data)
        return data
    }

    private func post(_ path: String, body: [String: Any]) async throws -> Data {
        try await request(path: path, method: "POST", body: body)
    }

    private func request(path: String, method: String, body: [String: Any]? = nil) async throws -> Data {
        var req = URLRequest(url: url(path))
        req.httpMethod = method
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await session.data(for: req)
        try check(resp, data)
        return data
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else {
            throw EngineError.badResponse("不是 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw EngineError.http(http.statusCode, msg ?? String(data: data, encoding: .utf8) ?? "")
        }
    }
}

enum EngineError: LocalizedError {
    case badResponse(String)
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .badResponse(let m): return m
        case .http(let code, let m): return "引擎返回 \(code): \(m)"
        }
    }
}

// MARK: - 线格式

struct EngineListView: Decodable {
    let torrents: [EngineTorrent]
}

struct EngineTorrent: Decodable {
    let id: Int64
    let info_hash: String
    let name: String
    let save_path: String
    let total_bytes: UInt64
    let progress_bytes: UInt64
    let uploaded_bytes: UInt64
    let state: String
    let finished: Bool
    let error: String?
    let down_bps: UInt64
    let up_bps: UInt64
    let eta_secs: UInt64?
    let peers: Int
    let seeds: Int
    let added_at: UInt64

    enum CodingKeys: String, CodingKey {
        case id, info_hash, name, save_path
        case total_bytes, progress_bytes, uploaded_bytes
        case state, finished, error
        case down_bps, up_bps, eta_secs, peers, seeds, added_at
    }
}

// MARK: - RSS 线格式

struct EngineRule: Decodable {
    let mustContain: String?
    let mustNotContain: String?
    let useRegex: Bool
    let category: String?
    let autoDownload: Bool
    let addPaused: Bool

    enum CodingKeys: String, CodingKey {
        case mustContain, mustNotContain, useRegex, category, autoDownload, addPaused
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mustContain = try c.decodeIfPresent(String.self, forKey: .mustContain)
        mustNotContain = try c.decodeIfPresent(String.self, forKey: .mustNotContain)
        useRegex = try c.decodeIfPresent(Bool.self, forKey: .useRegex) ?? false
        category = try c.decodeIfPresent(String.self, forKey: .category)
        autoDownload = try c.decodeIfPresent(Bool.self, forKey: .autoDownload) ?? false
        addPaused = try c.decodeIfPresent(Bool.self, forKey: .addPaused) ?? false
    }
}

struct EngineCategory: Decodable, Identifiable, Hashable {
    let name: String
    let savePath: String
    var id: String { name }
}

struct EngineFeed: Decodable, Identifiable {
    let id: UInt64
    let url: String
    let name: String
    let intervalSecs: UInt64
    let lastChecked: UInt64?
    let lastError: String?
    let rule: EngineRule
    let seenCount: Int

    var lastCheckedText: String {
        guard let lastChecked else { return "尚未检查" }
        let d = Date(timeIntervalSince1970: TimeInterval(lastChecked))
        return RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())
    }
}

struct EngineItem: Decodable, Identifiable {
    let key: String
    let title: String
    let link: String?
    let pageUrl: String?
    let pubDate: String?
    let sizeBytes: UInt64?
    let isNew: Bool

    var id: String { key }
}

// MARK: - 文件列表线格式

struct EngineFileList: Decodable {
    let files: [EngineFile]
    let selectedBytes: UInt64
    let totalBytes: UInt64
}

struct EngineFile: Decodable, Identifiable {
    let index: Int
    let path: String
    let components: [String]
    let length: UInt64
    let included: Bool

    var id: Int { index }
}
