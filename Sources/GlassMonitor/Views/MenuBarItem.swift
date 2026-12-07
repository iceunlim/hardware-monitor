import SwiftUI
import Core

/// One toggleable readout in the menu bar. Any combination can be active at
/// once; readouts of the same domain share one glyph and sit side by side,
/// told apart by their unit (°C vs %), so the label never jumps around.
enum MenuBarItem: String, CaseIterable, Identifiable {
    case cpuTemp
    case gpuTemp
    case cpuLoad
    case gpuLoad
    case memory
    case net

    var id: String { rawValue }

    /// The hardware domain a readout belongs to; one glyph per domain.
    enum Domain: CaseIterable {
        case cpu, gpu, memory, net

        /// 网络组不画图标：上下箭头本身已经表达方向和吞吐，去掉后能省下
        /// 一整列图标宽度。
        var symbol: String? {
            switch self {
            case .cpu: "cpu"
            case .gpu: "display"
            case .memory: "memorychip"
            case .net: nil
            }
        }
    }

    var domain: Domain {
        switch self {
        case .cpuTemp, .cpuLoad: .cpu
        case .gpuTemp, .gpuLoad: .gpu
        case .memory: .memory
        case .net: .net
        }
    }

    var title: String {
        switch self {
        case .cpuTemp: L10n.t("menubar.cpuTemp")
        case .gpuTemp: L10n.t("menubar.gpuTemp")
        case .cpuLoad: L10n.t("menubar.cpuLoad")
        case .gpuLoad: L10n.t("menubar.gpuLoad")
        case .memory: L10n.t("menubar.memory")
        case .net: L10n.t("menubar.net")
        }
    }

    /// Fixed-character tokens so the status item never changes width as values
    /// move — a jittering menu bar pushes every neighbouring icon around.
    /// Returns nil for a metric the hardware does not publish, so the caller can
    /// omit the readout instead of showing a fabricated zero.
    func text(_ snapshot: SystemSnapshot) -> String? {
        switch self {
        case .cpuTemp:
            return Self.degrees(snapshot.cpu.temperatureC)
        case .gpuTemp:
            return Self.degrees(snapshot.gpu.temperatureC)
        case .cpuLoad:
            return String(format: "%3.0f%%", snapshot.cpu.totalUsage)
        case .gpuLoad:
            guard let utilization = snapshot.gpu.utilization else { return nil }
            return String(format: "%3.0f%%", utilization)
        case .memory:
            return String(format: "%3.0f%%", snapshot.memory.pressurePercent)
        case .net:
            let down = Self.rate(snapshot.network.downloadBps)
            let up = Self.rate(snapshot.network.uploadBps)
            return "↓ \(down) ↑ \(up)"
        }
    }

    /// Same one-decimal precision as the cards, without the unit space so the
    /// token stays at five characters in the narrow menu bar.
    private static func degrees(_ value: Double?) -> String {
        guard let value else { return "   --°C" }
        return String(format: "%5.1f°C", value)
    }

    /// 菜单栏专用：`Num.compactRate` 到 100 就进位，数值右对齐到四位（含前导空格），
    /// 单位只取首字母；箭头后的空格由 `text(_:)` 显式给出，不依赖数值补白。
    private static func rate(_ bitsPerSecond: Double) -> String {
        let rate = Num.compactRate(bitsPerSecond)
        return String(format: "%4.1f", rate.value) + String(rate.unit.prefix(1))
    }
}
