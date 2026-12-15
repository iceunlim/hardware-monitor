import SwiftUI
import Core

/// The card stack shown inside the menu bar panel.
struct PanelBody: View {
    let snapshot: SystemSnapshot
    var histories = PanelBody.Histories()
    var interval: TimeInterval = 2
    var peripherals: [PeripheralBattery] = []
    var peripheralsNeedInputMonitoring = false
    var onRefreshPeripherals: (() -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil
    @EnvironmentObject private var settings: AppSettings

    struct Histories {
        var cpu: [Double] = []
        var gpu: [String: [Double]] = [:]
        var memory: [Double] = []
        var download: [Double] = []
        var upload: [Double] = []
        var interfaceDownload: [String: [Double]] = [:]
        var interfaceUpload: [String: [Double]] = [:]
        var cpuTemp: [Double] = []
        var gpuTemp: [String: [Double]] = [:]
    }

    var body: some View {
        GlassEffectContainer(spacing: Panel.spacing) { cards }
    }

    @ViewBuilder private var cards: some View {
        let histories = windowed
        VStack(alignment: .leading, spacing: Panel.spacing) {
            header
            HStack(spacing: Panel.spacing) {
                CPUCard(snapshot: snapshot, history: histories.cpu,
                        tempHistory: histories.cpuTemp,
                        showsPerCore: settings.showsPerCore,
                        coolerFan: snapshot.coolingFan(preferring: settings.cpuFanChannel))
                GPUCard(gpus: displayedGPUs, selection: $settings.selectedGPU,
                        usageHistory: histories.gpu, tempHistory: histories.gpuTemp)
            }
            HStack(spacing: Panel.spacing) {
                MemoryCard(snapshot: snapshot, history: histories.memory)
                NetworkCard(snapshot: snapshot.network,
                            selection: $settings.selectedNetworkInterface,
                            download: histories.download, upload: histories.upload,
                            interfaceDownload: histories.interfaceDownload,
                            interfaceUpload: histories.interfaceUpload)
            }
        }
    }

    private var header: some View {
        let showsPeripheralRow = settings.showsPeripherals
            && (!peripherals.isEmpty || peripheralsNeedInputMonitoring)

        return Group {
            if showsPeripheralRow {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        FanFlow(spacing: 6, lineSpacing: 5) {
                            ForEach(peripherals) { device in
                                PeripheralChip(
                                    device: device,
                                    customName: settings.peripheralAliases[device.id],
                                    onRefresh: onRefreshPeripherals,
                                    onRename: openSettings
                                )
                            }
                            if peripheralsNeedInputMonitoring {
                                PeripheralPermissionChip()
                            }
                        }
                        Spacer(minLength: 4)
                        settingsButton
                    }

                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(height: 0.5)

                    FanFlow(spacing: 6, lineSpacing: 5, pinLastToTrailing: true) {
                        ForEach(headerFans, id: \.channel) { fan in
                            FanChip(fan: fan)
                        }
                        uptimeLabel
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    FanFlow(spacing: 6, lineSpacing: 5, pinLastToTrailing: true) {
                        ForEach(headerFans, id: \.channel) { fan in
                            FanChip(fan: fan)
                        }
                        uptimeLabel
                    }
                    Spacer(minLength: 6)
                    settingsButton
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
    }

    private var uptimeLabel: some View {
        Text(Num.uptime(DeviceInfo.shared.uptime))
            .font(.mono(TypeScale.caption))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var settingsButton: some View {
        Button(action: openSettings) {
            Image(systemName: "slider.horizontal.3")
        }
        .controlSize(.small)
        .buttonStyle(.glass)
        .accessibilityLabel(L10n.t("settings.open"))
        .fixedSize()
    }

    private func openSettings() {
        onOpenSettings?()
        NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
    }

    /// 自动模式只列当前在转的风扇；关掉自动后完全按用户勾选显示。
    private var headerFans: [FanSample] {
        if settings.headerFansAuto {
            return snapshot.fans.filter { ($0.currentRPM ?? 0) > 0 }
        }
        return snapshot.fans.filter { settings.headerFanChannels.contains($0.channel) }
    }

    /// One card per GPU, not per accelerator: when no accelerator answered, the
/// fallback identity is still shown as the only card.
    private var displayedGPUs: [GPUSnapshot] {
        snapshot.gpus.isEmpty ? [snapshot.gpu] : snapshot.gpus
    }

    /// Every strip chart shows the same recent window, chosen in Settings.
    private var windowed: Histories {
        let count = max(2, Int((settings.curveMinutes * 60 / max(0.5, interval)).rounded()))
        func window(_ series: [Double]) -> [Double] { Array(series.suffix(count)) }
        return Histories(cpu: window(histories.cpu), gpu: histories.gpu.mapValues(window),
                         memory: window(histories.memory),
                         download: window(histories.download), upload: window(histories.upload),
                         interfaceDownload: histories.interfaceDownload.mapValues(window),
                         interfaceUpload: histories.interfaceUpload.mapValues(window),
                         cpuTemp: window(histories.cpuTemp), gpuTemp: histories.gpuTemp.mapValues(window))
    }
}

private struct PanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct RootView: View {
    var maxHeight: CGFloat = .greatestFiniteMagnitude
    var onHeight: ((CGFloat) -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil
    @State private var measured: CGFloat?
    @EnvironmentObject private var monitor: HardwareMonitor
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ZStack {
            BlurBackground()

            ScrollView(.vertical) {
                panel.background(GeometryReader { proxy in
                    Color.clear.preference(key: PanelHeightKey.self, value: proxy.size.height)
                })
            }
            .frame(height: min(measured ?? maxHeight, maxHeight))
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onPreferenceChange(PanelHeightKey.self) { height in
            measured = height
            onHeight?(min(height, maxHeight))
        }
    }

    private var panel: some View {
        PanelBody(snapshot: monitor.snapshot, histories: .init(
            cpu: monitor.cpuHistory,
            gpu: monitor.gpuHistories,
            memory: monitor.memoryHistory,
            download: monitor.downloadHistory,
            upload: monitor.uploadHistory,
            interfaceDownload: monitor.interfaceDownloadHistories,
            interfaceUpload: monitor.interfaceUploadHistories,
            cpuTemp: monitor.cpuTempHistory,
            gpuTemp: monitor.gpuTempHistories
        ), interval: monitor.interval,
                  peripherals: monitor.peripherals,
                  peripheralsNeedInputMonitoring: monitor.peripheralsNeedInputMonitoring,
                  onRefreshPeripherals: { monitor.refreshPeripherals(force: true) },
                  onOpenSettings: onOpenSettings)
        .environmentObject(settings)
        .padding(Panel.spacing)
    }
}
/// 顶栏的风扇与外设标签流式布局：一行放不下就自动换行，每行垂直居中，
/// 可将末尾的运行时长固定贴齐右下角。
private struct FanFlow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 4
    var pinLastToTrailing: Bool = false

    private struct LineItem {
        let subview: LayoutSubview
        let size: CGSize
        let xOffset: CGFloat
    }

    private struct Line {
        var items: [LineItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeLines(subviews: Subviews, maxWidth: CGFloat) -> [Line] {
        var lines: [Line] = []
        var current = Line()

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let nextX = current.items.isEmpty ? 0 : current.width + spacing
            if !current.items.isEmpty, nextX + size.width > maxWidth {
                lines.append(current)
                current = Line()
            }
            let xOffset = current.items.isEmpty ? 0 : current.width + spacing
            current.items.append(LineItem(subview: subview, size: size, xOffset: xOffset))
            current.width = xOffset + size.width
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty {
            lines.append(current)
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let lines = computeLines(subviews: subviews, maxWidth: maxWidth)
        let contentWidth = lines.map(\.width).max() ?? 0
        let totalHeight = lines.isEmpty
            ? 0
            : lines.map(\.height).reduce(0, +) + CGFloat(max(0, lines.count - 1)) * lineSpacing
        let width = (pinLastToTrailing && subviews.count > 1 && maxWidth.isFinite)
            ? maxWidth
            : min(contentWidth, maxWidth)
        return CGSize(width: width, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = computeLines(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY

        for lineIndex in lines.indices {
            let line = lines[lineIndex]
            for itemIndex in line.items.indices {
                let item = line.items[itemIndex]
                let isPinnedLast = pinLastToTrailing
                    && subviews.count > 1
                    && lineIndex == lines.count - 1
                    && itemIndex == line.items.count - 1
                let x = isPinnedLast
                    ? (bounds.maxX - item.size.width)
                    : (bounds.minX + item.xOffset)
                let itemY = y + (line.height - item.size.height) / 2
                item.subview.place(at: CGPoint(x: x, y: itemY),
                                   anchor: .topLeading,
                                   proposal: .init(item.size))
            }
            y += line.height + lineSpacing
        }
    }
}

/// 顶栏里的一路风扇读数：通道名 + 当前转速，用户可在齿轮菜单里选择显示哪些。
private struct FanChip: View {
    let fan: FanSample

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "fanblades")
                .font(.system(size: TypeScale.micro, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(fan.name)
                .font(.mono(TypeScale.caption))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.mono(TypeScale.caption, .medium))
        }
        .lineLimit(1)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
    }

    private var value: String {
        guard let rpm = fan.currentRPM else { return "—" }
        return rpm > 0 ? "\(Int(rpm.rounded())) RPM" : L10n.t("fan.stopped")
    }
}
