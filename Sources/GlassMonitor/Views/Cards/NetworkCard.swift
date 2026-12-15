import SwiftUI
import Core

struct NetworkCard: View {
    let snapshot: NetworkSnapshot
    @Binding var selection: String?
    let download: [Double]
    let upload: [Double]
    var interfaceDownload: [String: [Double]] = [:]
    var interfaceUpload: [String: [Double]] = [:]

    private var resolved: NetworkSnapshot {
        snapshot.resolved(selecting: selection)
    }

    private var historyKey: String? {
        snapshot.resolvedHistoryKey(selecting: selection)
    }

    private var activeDownload: [Double] {
        historyKey.map { interfaceDownload[$0] ?? [] } ?? download
    }

    private var activeUpload: [Double] {
        historyKey.map { interfaceUpload[$0] ?? [] } ?? upload
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            HStack(alignment: .top, spacing: 8) {
                direction(bitsPerSecond: resolved.downloadBps, session: resolved.sessionInBytes,
                          arrow: "arrow.down.left", color: Accent.network, trailing: false)
                Spacer(minLength: 0)
                direction(bitsPerSecond: resolved.uploadBps, session: resolved.sessionOutBytes,
                          arrow: "arrow.up.right", color: Accent.thermal, trailing: true)
            }

            ThroughputChart(download: activeDownload, upload: activeUpload)
                .frame(minHeight: 48, maxHeight: .infinity)
        }
        .glassCard(Accent.network)
    }

    private var header: some View {
        CardHeaderMenu(
            title: headerTitle,
            systemImage: "network",
            tint: Accent.network,
            showsMenu: snapshot.selectableInterfaces.count > 1 || selection != nil,
            entries: menuEntries
        )
    }

    private var menuEntries: [CardMenuEntry] {
        var items: [CardMenuEntry] = [
            .option(CardMenuOption(
                id: "__auto__",
                title: autoTitle,
                isSelected: selection == nil,
                action: { selection = nil }
            )),
            .option(CardMenuOption(
                id: NetworkSnapshot.allInterfacesID,
                title: L10n.t("network.allPhysical"),
                isSelected: selection == NetworkSnapshot.allInterfacesID,
                action: { selection = NetworkSnapshot.allInterfacesID }
            )),
        ]
        if !snapshot.selectableInterfaces.isEmpty {
            items.append(.separator("interfaces"))
            for iface in snapshot.selectableInterfaces {
                items.append(.option(CardMenuOption(
                    id: iface.name,
                    title: interfaceLabel(iface),
                    isSelected: selection == iface.name,
                    action: { selection = iface.name }
                )))
            }
        }
        return items
    }

    private var headerTitle: String {
        if selection == NetworkSnapshot.allInterfacesID {
            return L10n.t("network.titleAll")
        }
        if let name = resolved.activeInterface, !name.isEmpty {
            return L10n.format("network.titleWithInterface", name)
        }
        return L10n.t("network.title")
    }

    private var autoTitle: String {
        if let primary = snapshot.activeInterface, !primary.isEmpty {
            return L10n.format("network.autoWithInterface", primary)
        }
        return L10n.t("network.auto")
    }

    private func interfaceLabel(_ iface: NetworkInterfaceSample) -> String {
        if let display = iface.displayName, !display.isEmpty, display != iface.name {
            return "\(iface.name) · \(display)"
        }
        return iface.name
    }

    /// 固定宽度的数值与单位列：1000 进位、两位小数（如 `100.00 MB/s`），
    /// 数值恒为六字符，流量跳到 GB/s 也不会让卡片变形；箭头与读数之间留出空隙。
    private func direction(bitsPerSecond: Double, session: Double,
                           arrow: String, color: Color, trailing: Bool) -> some View {
        let rate = Num.fixedRate(bitsPerSecond)
        let total = Num.fixedBytes(session)
        return VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            HStack(spacing: 3) {
                if !trailing { arrowGlyph(arrow, color) }
                HStack(spacing: 2) {
                    Text(rate.value)
                        .font(.mono(TypeScale.headline, .semibold))
                        .lineLimit(1)
                        .frame(width: 60, alignment: .trailing)
                    Text(rate.unit)
                        .font(.mono(TypeScale.unit, .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 25, alignment: .leading)
                }
                if trailing { arrowGlyph(arrow, color) }
            }
            HStack(spacing: 2) {
                Text(total.value)
                    .font(.mono(TypeScale.caption))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
                Text(total.unit)
                    .font(.mono(TypeScale.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 16, alignment: .leading)
            }
        }
    }

    private func arrowGlyph(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: TypeScale.caption, weight: .bold))
            .foregroundStyle(color)
            .frame(width: 8)
    }
}

/// Download above the axis, upload below, sharing one time base and one scale
/// so the two directions stay comparable.
struct ThroughputChart: View {
    let download: [Double]
    let upload: [Double]

    var body: some View {
        Canvas { context, size in
            let midpoint = size.height / 2
            context.stroke(Path { path in
                path.move(to: CGPoint(x: 0, y: midpoint))
                path.addLine(to: CGPoint(x: size.width, y: midpoint))
            }, with: .color(.white.opacity(0.16)), lineWidth: 1)

            let peak = max(download.max() ?? 0, upload.max() ?? 0, 1)
            draw(download, in: &context, size: size, mid: midpoint, upward: true,
                 scale: peak, color: Accent.network)
            draw(upload, in: &context, size: size, mid: midpoint, upward: false,
                 scale: peak, color: Accent.thermal)
        }
    }

    private func draw(_ values: [Double], in context: inout GraphicsContext, size: CGSize,
                      mid: CGFloat, upward: Bool, scale: Double, color: Color) {
        guard values.count > 1 else { return }
        let step = size.width / CGFloat(values.count - 1)
        let span = mid - 1

        var line = Path()
        var area = Path()
        area.move(to: CGPoint(x: 0, y: mid))

        for (index, value) in values.enumerated() {
            let height = CGFloat(min(value / scale, 1)) * span
            let point = CGPoint(x: CGFloat(index) * step,
                                y: upward ? mid - height : mid + height)
            if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            area.addLine(to: point)
        }
        area.addLine(to: CGPoint(x: size.width, y: mid))
        area.closeSubpath()

        context.fill(area, with: .color(color.opacity(0.32)))
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
    }
}
