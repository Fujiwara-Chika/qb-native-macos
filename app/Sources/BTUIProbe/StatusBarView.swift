import SwiftUI

struct StatusBarView: View {
    @Environment(Store.self) private var store

    private let showPerf = ProcessInfo.processInfo.environment["TORRENT_DEBUG_PERF"] == "1"

    var body: some View {
        HStack(spacing: 10) {
            if !store.lastAction.isEmpty {
                Text(store.lastAction)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(.opacity)
            } else {
                Text("就绪")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)

            if showPerf {
                Text("刷新 \(Fmt.ms(store.perfLastMs)) · 峰值 \(Fmt.ms(store.perfMaxMs))")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(store.perfMaxMs > 16 ? Color.red : Color(nsColor: .tertiaryLabelColor))
                    .help("每次表格数据刷新耗时。16ms ≈ 60fps 的一帧预算。")
                Divider().frame(height: 13)
            }

            if !store.engineHint.isEmpty {
                enginePill
                Divider().frame(height: 13)
            }

            speedMetric(symbol: "arrow.down", value: Fmt.rate(store.totals.downRate), color: .accentColor)
            Divider().frame(height: 13)
            speedMetric(symbol: "arrow.up", value: Fmt.rate(store.totals.upRate), color: .green)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(.bar)
    }

    private var enginePill: some View {
        let color: Color = store.mode == .engine
            ? (store.engineConnected ? .green : .orange)
            : Color(nsColor: .tertiaryLabelColor)
        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(store.engineHint)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(store.mode == .engine ? .primary : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(color.opacity(0.12), in: Capsule())
    }

    private func speedMetric(symbol: String, value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color)
            Text(value)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .frame(width: 78, alignment: .leading)
        }
    }
}

extension Fmt {
    static func ms(_ v: Double) -> String {
        v < 10 ? String(format: "%.1fms", v) : String(format: "%.0fms", v)
    }
}
