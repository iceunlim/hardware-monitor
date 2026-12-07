import Foundation
import Core

enum Num {
    static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value >= 99.95 ? "100" : String(format: "%.0f", value)
    }

    static func celsius(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f °C", value)
    }

    static func watts(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value > 0, value < 10 { return String(format: "%.1f W", value) }
        return String(format: "%.0f W", value)
    }

    static func megahertz(_ value: Double?) -> String {
        guard let value, value > 0 else { return "—" }
        return "\(Int(value.rounded())) MHz"
    }

    static func gigahertz(_ value: Double?) -> String {
        guard let value, value > 0 else { return "—" }
        return String(format: "%.2f GHz", value)
    }

    /// 开机时长，按中文习惯保留最大两个单位。
    static func uptime(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds >= 60 else { return L10n.t("header.uptime.justStarted") }
        let total = Int(seconds)
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return L10n.format("header.uptime.daysHours", days, hours) }
        if hours > 0 { return L10n.format("header.uptime.hoursMinutes", hours, minutes) }
        return L10n.format("header.uptime.minutes", minutes)
    }

    /// Base clock, plus the firmware turbo ceiling when one is declared —
    /// e.g. `3.70~4.70 GHz`. Without a ceiling only the base clock is shown;
    /// with neither (Apple Silicon) the caller hides the label entirely.
    static func frequencyRange(base: Double?, ceiling: Double?) -> String {
        guard let base, base > 0 else {
            guard let ceiling, ceiling > 0 else { return "" }
            return gigahertz(ceiling)
        }
        if let ceiling, ceiling > base + 0.05 {
            return String(format: "%.2f~%.2f GHz", base, ceiling)
        }
        return String(format: "%.2f GHz", base)
    }

    static func degrees(_ value: Double?) -> String {
        guard let value else { return "--°" }
        return String(format: "%.0f°", value)
    }

    /// 每秒字节数，按 1000 进制分档，但达到 100 就进位到更大单位：
    /// 100 MB/s 显示成 0.1 GB/s，数值始终是 `aa.a` 的定宽形态。
    /// 输入沿用采样器的 bit/s，只在展示层除以 8；卡片与菜单栏共用同一分档。
    static func byteRate(_ bitsPerSecond: Double) -> (value: Double, unit: String) {
        let bytes = max(0, bitsPerSecond) / 8
        let ladder: [(scale: Double, unit: String)] = [(1, "B/s"), (1e3, "KB/s"), (1e6, "MB/s"), (1e9, "GB/s")]
        var index = 0
        // 99.95 而非 100：再往上格式化会进位成 100.0，固定宽度会破。
        while bytes >= ladder[index].scale * 99.95, index < ladder.count - 1 {
            index += 1
        }
        return (bytes / ladder[index].scale, ladder[index].unit)
    }

    /// 定宽字节速率：四字符 `aa.a` 数值加四字符单位（如 `GB/s`），供网络卡片使用。
    static func fixedRate(_ bitsPerSecond: Double) -> (value: String, unit: String) {
        let rate = byteRate(bitsPerSecond)
        return (String(format: "%4.1f", rate.value), rate.unit)
    }

    /// Fixed-shape byte total: six characters of value plus a two-letter unit.
    static func fixedBytes(_ bytes: Double) -> (value: String, unit: String) {
        let units = ["KB", "MB", "GB", "TB"]
        var value = max(0, bytes) / 1024
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        return (String(format: "%6.1f", value), units[index])
    }
}
