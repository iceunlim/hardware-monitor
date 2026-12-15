import SwiftUI
import Core

struct MemoryCard: View {
    let snapshot: SystemSnapshot
    let history: [Double]

    private var memory: MemorySnapshot { snapshot.memory }

    private var segments: [(bytes: Double, color: Color, label: String)] {
        [
            (memory.appBytes, Accent.Memory.app, L10n.t("memory.legend.app")),
            (memory.wiredBytes, Accent.Memory.wired, L10n.t("memory.legend.wired")),
            (memory.compressedBytes, Accent.Memory.compressed, L10n.t("memory.legend.compressed")),
            (memory.cachedBytes, Accent.Memory.cached, L10n.t("memory.legend.cached")),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardHeader(title: L10n.t("memory.title"), systemImage: "memorychip", tint: Accent.memory)

            HStack(alignment: .center, spacing: 10) {
                UsageRing(percent: memory.pressurePercent, color: Accent.memory,
                          label: "\(Num.percent(memory.pressurePercent))%")
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 3) {
                    MetricRow(label: L10n.t("memory.used"), value: ByteFormat.string(memory.usedBytes))
                    MetricRow(label: L10n.t("memory.total"), value: ByteFormat.string(memory.totalBytes))
                    MetricRow(label: L10n.t("memory.compressed"), value: ByteFormat.string(memory.compressedBytes))
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                SegmentedBar(segments: segments.map { ($0.bytes, $0.color) })
                    .frame(height: 6)

                HStack(spacing: 8) {
                    ForEach(segments, id: \.label) { segment in
                        MiniLegend(color: segment.color, text: segment.label, dotSize: 5, spacing: 3)
                    }
                }

                Sparkline(values: history, color: Accent.memory, ceiling: 100)
                    .frame(height: 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .glassCard(Accent.memory)
    }
}

/// A proportional strip, the way Activity Monitor draws memory pressure.
struct SegmentedBar: View {
    let segments: [(Double, Color)]

    var body: some View {
        GeometryReader { proxy in
            let total = segments.reduce(0) { $0 + $1.0 }
            HStack(spacing: 1.5) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    if segment.0 > 0 {
                        Capsule()
                            .fill(segment.1)
                            .frame(width: max(2, proxy.size.width * CGFloat(segment.0 / max(total, 1))))
                    }
                    if index == segments.count - 1 {
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
