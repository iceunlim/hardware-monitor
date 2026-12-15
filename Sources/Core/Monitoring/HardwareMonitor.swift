import Foundation
import Combine

/// Drives the sampling loop and keeps rolling history for the sparklines.
///
/// Sampling happens off the main thread — SMC reads and registry walks add up
/// across ~100 keys — and only the finished snapshot is published.
public final class HardwareMonitor: ObservableObject {
    @Published public private(set) var snapshot = SystemSnapshot()
    @Published public private(set) var cpuHistory: [Double] = []
    /// Keyed by `GPUSnapshot.id` so switching the card between GPUs never
    /// blends one device's curve into another's.
    @Published public private(set) var gpuHistories: [String: [Double]] = [:]
    @Published public private(set) var memoryHistory: [Double] = []
    @Published public private(set) var downloadHistory: [Double] = []
    @Published public private(set) var uploadHistory: [Double] = []
    @Published public private(set) var interfaceDownloadHistories: [String: [Double]] = [:]
    @Published public private(set) var interfaceUploadHistories: [String: [Double]] = [:]
    @Published public private(set) var cpuTempHistory: [Double] = []
    @Published public private(set) var gpuTempHistories: [String: [Double]] = [:]
    @Published public private(set) var sessionPeakDownload: Double = 0
    @Published public private(set) var sessionPeakUpload: Double = 0
    @Published public private(set) var isSampling = false
    @Published public private(set) var peripherals: [PeripheralBattery] = []
    @Published public private(set) var peripheralsNeedInputMonitoring = false

    public let deviceInfo = DeviceInfo.shared
    public private(set) var interval: TimeInterval = 2

    private let cpu = CPUSampler()
    private let memory = MemorySampler()
    private let network = NetworkSampler()
    private let gpu = GPUSampler()
    private let fans = FanReader()
    private let temperatures = TemperatureReader()
    private let peripheralReader = PeripheralBatteryReader()

    private let queue = DispatchQueue(label: "glassmonitor.sampling", qos: .utility)
    private let peripheralQueue = DispatchQueue(label: "glassmonitor.peripherals", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var peripheralTimer: DispatchSourceTimer?
    private var lastPeripheralRefresh: Date = .distantPast
    private var hasPeripheralSnapshot = false
    private let historyLength = 300

    public init() {}

    deinit {
        timer?.cancel()
        peripheralTimer?.cancel()
    }

    public func start(interval: TimeInterval = 2) {
        stop()
        self.interval = max(0.5, interval)

        // Prime the delta-based samplers so the first published tick is real.
        queue.async { [weak self] in
            guard let self else { return }
            _ = self.cpu.read()
            _ = self.network.read()
        }

        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + self.interval, repeating: self.interval)
        source.setEventHandler { [weak self] in self?.sample() }
        timer = source
        source.resume()

        DispatchQueue.main.async { self.isSampling = true }
    }

    public func stop() {
        timer?.cancel()
        timer = nil
        peripheralQueue.async { [weak self] in
            self?.peripheralTimer?.cancel()
            self?.peripheralTimer = nil
        }
        DispatchQueue.main.async { self.isSampling = false }
    }

    /// Starts low-frequency peripheral battery polling only while the panel is
    /// visible so wireless mice and keyboards can sleep undisturbed otherwise.
    public func setPanelVisible(_ visible: Bool) {
        peripheralQueue.async { [weak self] in
            guard let self else { return }
            if visible {
                self.refreshPeripheralsOnQueue(force: !self.hasPeripheralSnapshot)
                self.peripheralTimer?.cancel()
                let source = DispatchSource.makeTimerSource(queue: self.peripheralQueue)
                source.schedule(deadline: .now() + 30, repeating: 30)
                source.setEventHandler { [weak self] in
                    self?.refreshPeripheralsOnQueue(force: true)
                }
                self.peripheralTimer = source
                source.resume()
            } else {
                self.peripheralTimer?.cancel()
                self.peripheralTimer = nil
            }
        }
    }

    public func refreshPeripherals(force: Bool = false) {
        peripheralQueue.async { [weak self] in
            self?.refreshPeripheralsOnQueue(force: force)
        }
    }

    private func refreshPeripheralsOnQueue(force: Bool) {
        let now = Date()
        if !force && now.timeIntervalSince(lastPeripheralRefresh) < 5 {
            return
        }
        lastPeripheralRefresh = now
        let result = peripheralReader.readAll()
        hasPeripheralSnapshot = !result.devices.isEmpty || result.needsInputMonitoring
        DispatchQueue.main.async {
            self.peripherals = result.devices
            self.peripheralsNeedInputMonitoring = result.needsInputMonitoring
        }
    }

    public func updateInterval(_ newValue: TimeInterval) {
        guard newValue != interval else { return }
        // Histories are evenly spaced at `interval`; mixing cadences would
        // distort the time axis of the trend charts.
        cpuHistory = []
        gpuHistories = [:]
        memoryHistory = []
        downloadHistory = []
        uploadHistory = []
        interfaceDownloadHistories = [:]
        interfaceUploadHistories = [:]
        cpuTempHistory = []
        gpuTempHistories = [:]
        start(interval: newValue)
    }

    private func sample() {
        var next = SystemSnapshot()
        next.date = Date()

        // SMC is opened lazily and stays open; failure just means no fan/temp data.
        SMCClient.shared.open()

        next.cpu = cpu.read()
        next.memory = memory.read()
        next.network = network.read()
        next.gpus = gpu.readAll()
        next.gpu = next.gpus[0]
        next.fans = fans.read()
        next.temperatures = temperatures.read()
        next.cpu.temperatureC = next.cpuTemperature
        if next.gpu.temperatureC == nil { next.gpu.temperatureC = temperatures.gpuTemperature }
        next.gpus[0] = next.gpu

        let download = next.network.downloadBps
        let upload = next.network.uploadBps

        DispatchQueue.main.async {
            self.snapshot = next
            self.append(download, to: \.downloadHistory, scaling: 1)
            self.append(upload, to: \.uploadHistory, scaling: 1)
            self.appendNetworkInterfaces(next.network.interfaces)
            self.append(next.cpu.totalUsage, to: \.cpuHistory, scaling: 1)
            self.appendGPUs(next.gpus)
            self.append(next.memory.pressurePercent, to: \.memoryHistory, scaling: 1)
            self.append(next.cpu.temperatureC ?? self.cpuTempHistory.last ?? 0,
                        to: \.cpuTempHistory, scaling: 1)
            self.sessionPeakDownload = max(self.sessionPeakDownload, download)
            self.sessionPeakUpload = max(self.sessionPeakUpload, upload)
        }
    }

    private func appendGPUs(_ gpus: [GPUSnapshot]) {
        let ids = Set(gpus.map(\.id))
        gpuHistories = gpuHistories.filter { ids.contains($0.key) }
        gpuTempHistories = gpuTempHistories.filter { ids.contains($0.key) }
        for gpu in gpus {
            let usage = gpuHistories[gpu.id] ?? []
            gpuHistories[gpu.id] = Array((usage + [gpu.utilization ?? 0]).suffix(historyLength))
            let temps = gpuTempHistories[gpu.id] ?? []
            gpuTempHistories[gpu.id] = Array(
                (temps + [gpu.temperatureC ?? temps.last ?? 0]).suffix(historyLength))
        }
    }

    private func appendNetworkInterfaces(_ interfaces: [NetworkInterfaceSample]) {
        let names = Set(interfaces.map(\.name))
        interfaceDownloadHistories = interfaceDownloadHistories.filter { names.contains($0.key) }
        interfaceUploadHistories = interfaceUploadHistories.filter { names.contains($0.key) }
        for iface in interfaces {
            let dl = interfaceDownloadHistories[iface.name] ?? []
            interfaceDownloadHistories[iface.name] = Array((dl + [iface.downloadBps]).suffix(historyLength))
            let ul = interfaceUploadHistories[iface.name] ?? []
            interfaceUploadHistories[iface.name] = Array((ul + [iface.uploadBps]).suffix(historyLength))
        }
    }

    private func append(_ value: Double,
                        to keyPath: ReferenceWritableKeyPath<HardwareMonitor, [Double]>,
                        scaling: Double) {
        let series = self[keyPath: keyPath] + [value * scaling]
        self[keyPath: keyPath] = Array(series.suffix(historyLength))
    }
}
