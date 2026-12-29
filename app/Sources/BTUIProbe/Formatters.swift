import Foundation

enum Fmt {
    private static let sizeUnits = ["B", "KiB", "MiB", "GiB", "TiB"]

    static func size(_ bytes: Int64) -> String {
        var v = Double(bytes)
        var i = 0
        while v >= 1024, i < sizeUnits.count - 1 { v /= 1024; i += 1 }
        if i == 0 { return "\(Int(v)) \(sizeUnits[i])" }
        return String(format: v >= 100 ? "%.0f %@" : "%.1f %@", v, sizeUnits[i])
    }

    static func rate(_ bytesPerSec: Double) -> String {
        guard bytesPerSec > 0 else { return "0 B/s" }
        return size(Int64(bytesPerSec)) + "/s"
    }

    static func eta(_ seconds: TimeInterval?) -> String {
        guard let s = seconds, s.isFinite, s > 0 else { return "∞" }
        if s >= 86_400 * 30 { return "∞" }
        let d = Int(s) / 86_400
        let h = (Int(s) % 86_400) / 3600
        let m = (Int(s) % 3600) / 60
        if d > 0 { return "\(d) 天 \(h) 小时" }
        if h > 0 { return "\(h) 小时 \(m) 分" }
        return "\(m) 分"
    }

    /// 表格里用的紧凑写法（qb 风格）：2h 21m / 3d 4h / 45m
    static func etaCompact(_ seconds: TimeInterval?) -> String {
        guard let s = seconds, s.isFinite, s > 0, s < 86_400 * 30 else { return "∞" }
        let d = Int(s) / 86_400
        let h = (Int(s) % 86_400) / 3600
        let m = (Int(s) % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(max(m, 1))m"
    }

    static func percent(_ v: Double) -> String {
        String(format: "%.1f%%", v * 100)
    }

    static func ratio(_ v: Double) -> String {
        String(format: "%.2f", v)
    }
}

/// 固定种子的伪随机数，保证每次启动数据一致，便于对比手感。
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var x = state
        x ^= x >> 33
        x = x &* 0xff51afd7ed558ccd
        x ^= x >> 33
        return x
    }

    mutating func int(_ range: Range<Int>) -> Int {
        guard range.count > 0 else { return range.lowerBound }
        return range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func double() -> Double {
        Double(next() % 1_000_000) / 1_000_000.0
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[int(0..<items.count)]
    }
}
