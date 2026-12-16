import AppKit
import SwiftUI
import Combine
import ServiceManagement
import Core

/// Menu bar presence built on NSStatusItem so the readout refreshes on every
/// sample (SwiftUI's MenuBarExtra label does not), with a borderless NSPanel
/// hosting the Liquid Glass panel. Left click toggles the panel, right click
/// offers the display-combination menu directly on the icon.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let monitor = HardwareMonitor()
    let settings: AppSettings
    let updater: UpdateController

    override init() {
        let settings = AppSettings()
        self.settings = settings
        updater = UpdateController(settings: settings)
        super.init()
    }

    private var statusItem: NSStatusItem!
    private var panelController: PanelController!
    private var settingsWindowController: SettingsWindowController?
    private var settingsObserver: NSObjectProtocol?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--selftest-loginitem") {
            runLoginItemSelfTest()
            return
        }
        SelfShot.runIfRequested(monitor: monitor, settings: settings)
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imageHugsTitle = true
        }

        panelController = PanelController(statusItem: statusItem, monitor: monitor, settings: settings)
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .openSettingsWindow, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.showSettings() }
        }

        monitor.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshLabel() }
            .store(in: &cancellables)
        settings.$menuBarItems
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshLabel()
                self?.panelController.reanchor()
            }
            .store(in: &cancellables)
        settings.$selectedGPU
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshLabel() }
            .store(in: &cancellables)
        settings.$selectedNetworkInterface
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshLabel() }
            .store(in: &cancellables)
        settings.$interval
            .receive(on: DispatchQueue.main)
            .sink { [weak self] interval in self?.monitor.updateInterval(interval) }
            .store(in: &cancellables)

        refreshLabel()
        monitor.start(interval: settings.interval)

        if CommandLine.arguments.contains("--selfpanel") || CommandLine.arguments.contains("--selfpopover") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                self?.panelController.show()
            }
        }
    }

    /// One glyph per hardware domain followed by its selected readouts (temp
    /// in °C, load in %), drawn into a single image so one status item shows
    /// icon-labelled groups. Colors resolve inside the drawing handler so
    /// dark/light menu bars and wallpaper tinting stay correct without
    /// rebuilding on appearance changes.
    private func refreshLabel() {
        guard let button = statusItem.button else { return }
        var snapshot = monitor.snapshot
        if let selected = settings.selectedGPU,
           let gpu = snapshot.gpus.first(where: { $0.id == selected }) {
            snapshot.gpu = gpu
        }
        snapshot.network = snapshot.network.resolved(selecting: settings.selectedNetworkInterface)
        let groups = MenuBarItem.Domain.allCases.compactMap { domain -> (symbol: String?, texts: [String])? in
            let texts = MenuBarItem.allCases
                .filter { $0.domain == domain && settings.menuBarItems.contains($0) }
                .compactMap { $0.text(snapshot) }
            guard !texts.isEmpty else { return nil }
            return (domain.symbol, texts)
        }
        button.title = ""
        button.imagePosition = .imageOnly

        guard !groups.isEmpty else {
            let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            button.image = NSImage(systemSymbolName: "gauge.medium", accessibilityDescription: AppInfo.displayName)?
                .withSymbolConfiguration(configuration)
            button.image?.isTemplate = true
            return
        }

        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        // 图标、读数、箭头之间共用这一个间距，组内与组间的空隙才不会各不一样。
        let gap: CGFloat = 6
        let height: CGFloat = 22

        func attributes(for color: NSColor? = nil) -> [NSAttributedString.Key: Any] {
            var result: [NSAttributedString.Key: Any] = [.font: font]
            if let color { result[.foregroundColor] = color }
            return result
        }

        func width(_ text: String) -> CGFloat {
            ceil((text as NSString).size(withAttributes: attributes()).width)
        }

        var iconWidths: [String: CGFloat] = [:]
        for group in groups {
            guard let symbol = group.symbol else { continue }
            iconWidths[symbol] = ceil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfiguration)?.size.width ?? 12)
        }

        // 每个读数按固定宽度右对齐后按同一个间距顺排，图像宽度不抖动也不留尾部空白。
        var placed: [(x: CGFloat, text: String?, symbol: String?)] = []
        var cursor: CGFloat = 0
        for group in groups {
            if let symbol = group.symbol {
                let iconWidth = iconWidths[symbol] ?? 12
                placed.append((cursor, nil, symbol))
                cursor += iconWidth + gap
            }
            for text in group.texts {
                placed.append((cursor, text, nil))
                cursor += width(text) + gap
            }
        }
        if !placed.isEmpty { cursor -= gap }
        let total = cursor

        let image = NSImage(size: NSSize(width: ceil(total), height: height), flipped: false) { rect in
            let color = NSColor.labelColor
            let tinted = NSImage.SymbolConfiguration(paletteColors: [color])
            for segment in placed {
                if let symbol = segment.symbol,
                   let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                       .withSymbolConfiguration(symbolConfiguration)?
                       .withSymbolConfiguration(tinted) {
                    glyph.draw(in: NSRect(x: segment.x,
                                          y: (rect.height - glyph.size.height) / 2,
                                          width: glyph.size.width, height: glyph.size.height))
                }
                if let text = segment.text {
                    let size = (text as NSString).size(withAttributes: attributes(for: color))
                    (text as NSString).draw(at: NSPoint(x: segment.x,
                                                        y: (rect.height - size.height) / 2),
                                            withAttributes: attributes(for: color))
                }
            }
            return true
        }
        image.isTemplate = false
        button.image = image
    }

    /// Registers then immediately unregisters the login item, printing each
    /// status so the SMAppService path can be verified without leaving a
    /// persistent change behind.
    private func runLoginItemSelfTest() {
        let service = SMAppService.mainApp
        print("status before: \(service.status.rawValue)")
        do {
            try service.register()
            print("register ok, status: \(service.status.rawValue)")
            try service.unregister()
            print("unregister ok, status: \(service.status.rawValue)")
        } catch {
            print("selftest error: \(error)")
        }
        NSApp.terminate(nil)
    }

    private func showSettings() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(settings: settings,
                                                                monitor: monitor,
                                                                updater: updater)
        }
        settingsWindowController?.present()
    }

    /// Left click toggles the panel; right click dismisses it and drops the
    /// display-combination menu right under the icon.
    @objc private func handleClick(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            panelController.hide()
            showModeMenu()
            return
        }
        panelController.toggle()
    }

    private func showModeMenu() {
        let menu = NSMenu()
        for item in MenuBarItem.allCases {
            let entry = NSMenuItem(title: item.title, action: #selector(toggleItem(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = item.rawValue
            let selected = settings.menuBarItems.contains(item)
            entry.state = selected ? .on : .off
            entry.applyMonoStyle(weight: selected ? .medium : .regular)
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: L10n.t("menu.settings"),
                                      action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.applyMonoStyle()
        menu.addItem(settingsItem)
        let updates = NSMenuItem(title: L10n.t("menu.checkUpdates"),
                                 action: #selector(checkForUpdates), keyEquivalent: "")
        updates.target = self
        updates.applyMonoStyle()
        menu.addItem(updates)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: L10n.format("menu.quit", AppInfo.displayName), action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        quit.applyMonoStyle()
        menu.addItem(quit)
        if let button = statusItem.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 6), in: button)
        }
    }

    @objc private func toggleItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let item = MenuBarItem(rawValue: raw) else { return }
        if settings.menuBarItems.contains(item) {
            settings.menuBarItems.remove(item)
        } else {
            settings.menuBarItems.insert(item)
        }
    }

    @objc private func openSettingsFromMenu() {
        showSettings()
    }

    @objc private func checkForUpdates() {
        showSettings()
        Task { await updater.check() }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}