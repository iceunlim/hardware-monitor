import SwiftUI
import AppKit
import IOKit.hid
import Core

/// Compact header pill showing one peripheral's icon, shortened model name,
/// charging indicator, mini battery bar, and percentage. Clicking refreshes.
struct PeripheralChip: View {
    let device: PeripheralBattery
    var customName: String? = nil
    var onRefresh: (() -> Void)? = nil
    var onRename: (() -> Void)? = nil

    var body: some View {
        Button {
            onRefresh?()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.system(size: TypeScale.unit, weight: .semibold))
                    .foregroundStyle(device.isAsleep ? AnyShapeStyle(.secondary) : AnyShapeStyle(Accent.peripheral))

                Text(shortName)
                    .font(.mono(TypeScale.unit))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if device.isAsleep {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: TypeScale.micro, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                if device.chargingState == .charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: TypeScale.caption, weight: .semibold))
                        .foregroundStyle(.green)
                } else if device.chargingState == .full {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: TypeScale.caption, weight: .semibold))
                        .foregroundStyle(.green)
                }

                MiniBatteryBar(percent: device.percent, chargingState: device.chargingState)

                Text(device.percent.map { "\($0)%" } ?? "—")
                    .font(.mono(TypeScale.unit, .semibold))
                    .foregroundStyle(valueColor)
            }
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(pillFill))
        }
        .buttonStyle(.plain)
        .help(tooltipText)
        .contextMenu {
            if let onRefresh {
                Button(L10n.t("peripherals.refresh")) { onRefresh() }
            }
            if let onRename {
                Button(L10n.t("peripherals.rename")) { onRename() }
            }
        }
    }

    static func iconName(for kind: PeripheralBattery.Kind) -> String {
        switch kind {
        case .keyboard: return "keyboard.fill"
        case .mouse: return "computermouse.fill"
        case .trackpad: return "hand.draw.fill"
        case .headphones: return "airpodspro"
        case .gamepad: return "gamecontroller.fill"
        case .other: return "dot.radiowaves.left.and.right"
        }
    }

    static func defaultDisplayName(for device: PeripheralBattery) -> String {
        if device.isGenericName {
            switch device.kind {
            case .keyboard: return L10n.t("peripherals.generic.keyboard")
            case .mouse: return L10n.t("peripherals.generic.mouse")
            case .trackpad, .headphones, .gamepad, .other:
                return L10n.t("peripherals.generic.device")
            }
        }
        let suffixes = [
            " Gaming Mouse",
            " Wireless Mouse",
            " Gaming Keyboard",
            " Wireless Keyboard",
        ]
        for suffix in suffixes where device.name.hasSuffix(suffix) {
            let trimmed = String(device.name.dropLast(suffix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return device.name
    }

    private var iconName: String {
        Self.iconName(for: device.kind)
    }

    private var shortName: String {
        if let customName = customName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customName.isEmpty {
            return customName
        }
        return Self.defaultDisplayName(for: device)
    }

    private var pillFill: Color {
        if device.chargingState == .charging || device.chargingState == .full {
            return Color.green.opacity(0.14)
        }
        if let pct = device.percent, pct <= 15, !device.isAsleep {
            return Color.red.opacity(0.16)
        }
        return Color.primary.opacity(0.08)
    }

    private var valueColor: Color {
        if device.chargingState == .charging || device.chargingState == .full {
            return .green
        }
        if device.isAsleep { return .secondary }
        if let pct = device.percent {
            if pct <= 15 { return .red }
            if pct <= 30 { return .orange }
        }
        return .primary
    }

    private var tooltipText: String {
        var parts: [String] = []
        if let customName = customName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customName.isEmpty, customName != device.name {
            parts.append("\(customName) (\(device.name))")
        } else {
            parts.append(device.name)
        }
        if let pct = device.percent { parts.append("\(pct)%") }
        switch device.chargingState {
        case .charging: parts.append(L10n.t("peripherals.charging"))
        case .full: parts.append(L10n.t("peripherals.full"))
        case .discharging, .unknown: break
        }
        if device.isAsleep { parts.append(L10n.t("peripherals.asleep")) }
        if let mv = device.voltageMillivolts { parts.append("\(mv) mV") }
        return parts.joined(separator: " · ")
    }
}

private struct MiniBatteryBar: View {
    let percent: Int?
    let chargingState: PeripheralBattery.ChargingState

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.15))
            if let percent {
                let fraction = CGFloat(min(100, max(0, percent))) / 100
                Capsule()
                    .fill(barColor(for: percent))
                    .frame(width: max(3, 18 * fraction))
            }
        }
        .frame(width: 18, height: 5)
    }

    private func barColor(for percent: Int) -> Color {
        if chargingState == .charging || chargingState == .full {
            return .green
        }
        if percent <= 15 { return .red }
        if percent <= 30 { return .orange }
        return .green
    }
}

/// Compact header pill prompting for Input Monitoring when a 2.4G HID device is blocked.
struct PeripheralPermissionChip: View {
    var body: some View {
        Button {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "lock.shield")
                    .font(.system(size: TypeScale.unit, weight: .semibold))
                Text(L10n.t("peripherals.permissionChip"))
                    .font(.mono(TypeScale.unit, .medium))
            }
            .lineLimit(1)
            .foregroundStyle(.primary.opacity(0.9))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.orange.opacity(0.16)))
        }
        .buttonStyle(.plain)
        .help(L10n.t("peripherals.permissionHint"))
    }
}
