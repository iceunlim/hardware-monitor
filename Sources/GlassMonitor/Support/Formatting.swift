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

    static func rpm(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value > 0 ? "\(Int(value.rounded())) RPM" : L10n.t("fan.stopped")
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

    private static let byteLadder: [(scale: Double, unit: String)] = [
        (1, "B/s"), (1e3, "KB/s"), (1e6, "MB/s"), (1e9, "GB/s"), (1e12, "TB/s")
    ]

    private static func rate(_ bitsPerSecond: Double, rollover: Double) -> (value: Double, unit: String) {
        let bytes = max(0, bitsPerSecond) / 8
        var index = 0
        while bytes >= byteLadder[index].scale * rollover, index < byteLadder.count - 1 {
            index += 1
        }
        return (bytes / byteLadder[index].scale, byteLadder[index].unit)
    }

    /// 菜单栏用的紧凑口径：100 就进位，数值固定 `aa.a` 一位小数，
    /// 单位只有一个字母，宽度不随速率跳动。
    static func compactRate(_ bitsPerSecond: Double) -> (value: Double, unit: String) {
        rate(bitsPerSecond, rollover: 99.95)
    }

    /// 卡片用的精确口径：1000 才进位、保留两位小数，如 `100.00 MB/s`。
    static func preciseRate(_ bitsPerSecond: Double) -> (value: Double, unit: String) {
        rate(bitsPerSecond, rollover: 999.995)
    }

    /// 定宽字节速率：六字符数值加四字符单位（如 `MB/s`），供网络卡片使用。
    static func fixedRate(_ bitsPerSecond: Double) -> (value: String, unit: String) {
        let rate = preciseRate(bitsPerSecond)
        return (String(format: "%6.2f", rate.value), rate.unit)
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
