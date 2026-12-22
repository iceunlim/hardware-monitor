import Foundation
import IOKit
import IOKit.hid
import IOKit.ps

/// Reads battery percentage and charging status from:
/// 1. Standard macOS Bluetooth / Apple peripherals via IORegistry (`BatteryPercent`).
/// 2. macOS IOKit Accessory Power Sources (`IOPSCopyPowerSourcesByType`), which
///    covers BLE GATT Battery Service (0x180F) keyboards/mice and AirPods that
///    macOS exposes to `pmset -g accps` without publishing IORegistry `BatteryPercent`.
/// 3. Logitech HID++ 2.0 wireless receivers and wired USB devices (`VID 0x046D`, `0xFF00`).
/// 4. Compx 2.4G keyboards (`0x13/0x4A`) and mice (`0x08/0x04`) (`VID 0x3554` / `0x25A7`).
/// 5. Razer 90-byte feature report peripherals (`VID 0x1532`).
/// 6. SteelSeries 64/65-byte `0x92/0xD2` peripherals (`VID 0x1038`).
///
/// Connections are opened and closed per read so the driver never holds an
/// exclusive or long-lived handle while the panel is closed.
public final class PeripheralBatteryReader {
    private let lock = NSLock()
    private var cache: [String: PeripheralBattery] = [:]

    public init() {}

    public func readAll() -> PeripheralBatteryScanResult {
        var live: [PeripheralBattery] = []
        var attachedReceiverKeys = Set<String>()
        var needsInputMonitoring = false
        var blockedDevices: [String] = []

        let ioreg = readIORegistryPeripherals()
        live.append(contentsOf: ioreg.devices)
        live.append(contentsOf: readAccessoryPowerSources(excluding: ioreg.crossSourceKeys))

        let hidResult = readHIDPeripherals()
        live.append(contentsOf: hidResult.devices)
        attachedReceiverKeys.formUnion(hidResult.attachedReceiverKeys)
        if hidResult.needsInputMonitoring { needsInputMonitoring = true }
        blockedDevices.append(contentsOf: hidResult.blockedDevices)

        lock.lock()
        let merged = Self.deduplicateAndMerge(
            live: live,
            attachedReceiverKeys: attachedReceiverKeys,
            cache: &cache
        )
        lock.unlock()

        return PeripheralBatteryScanResult(
            devices: merged,
            needsInputMonitoring: needsInputMonitoring,
            blockedDevices: blockedDevices
        )
    }

    /// Enumerates non-Apple / vendor HID interfaces for remote diagnostics
    /// (`sysdump --hid-dump`).
    public static func enumerateVendorHIDDevices() -> [String] {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(mgr, nil)
        _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let devSet = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else {
            return []
        }

        let sorted = Array(devSet).sorted { lhs, rhs in
            let v0 = HIDSupport.intProp(lhs, kIOHIDVendorIDKey) ?? 0
            let v1 = HIDSupport.intProp(rhs, kIOHIDVendorIDKey) ?? 0
            if v0 != v1 { return v0 < v1 }
            let p0 = HIDSupport.intProp(lhs, kIOHIDProductIDKey) ?? 0
            let p1 = HIDSupport.intProp(rhs, kIOHIDProductIDKey) ?? 0
            if p0 != p1 { return p0 < p1 }
            let up0 = HIDSupport.intProp(lhs, kIOHIDPrimaryUsagePageKey) ?? 0
            let up1 = HIDSupport.intProp(rhs, kIOHIDPrimaryUsagePageKey) ?? 0
            return up0 < up1
        }

        var lines: [String] = []
        for dev in sorted {
            let vid = HIDSupport.intProp(dev, kIOHIDVendorIDKey) ?? 0
            let up = HIDSupport.intProp(dev, kIOHIDPrimaryUsagePageKey) ?? 0
            guard vid != 0x05AC || up >= 0xFF00 else { continue }
            let pid = HIDSupport.intProp(dev, kIOHIDProductIDKey) ?? 0
            let u = HIDSupport.intProp(dev, kIOHIDPrimaryUsageKey) ?? 0
            let maxIn = HIDSupport.intProp(dev, kIOHIDMaxInputReportSizeKey) ?? 0
            let maxOut = HIDSupport.intProp(dev, kIOHIDMaxOutputReportSizeKey) ?? 0
            let maxFeat = HIDSupport.intProp(dev, kIOHIDMaxFeatureReportSizeKey) ?? 0
            let mfg = HIDSupport.strProp(dev, kIOHIDManufacturerKey)
            let product = HIDSupport.strProp(dev, kIOHIDProductKey)
            lines.append(String(
                format: "VID=0x%04X PID=0x%04X Usage=0x%04X:0x%04X In/Out/Feat=%d/%d/%d Mfg='%@' Product='%@'",
                vid, pid, up, u, maxIn, maxOut, maxFeat, mfg, product
            ))
        }
        return lines
    }

    // MARK: - Cache & Deduplication

    static func deduplicateAndMerge(
        live: [PeripheralBattery],
        attachedReceiverKeys: Set<String>,
        cache: inout [String: PeripheralBattery]
    ) -> [PeripheralBattery] {
        for device in live {
            cache[device.id] = device
        }

        cache = cache.filter { _, entry in
            guard let receiverKey = entry.receiverKey else {
                return live.contains(where: { $0.id == entry.id })
            }
            return attachedReceiverKeys.contains(receiverKey)
        }

        let liveIDs = Set(live.map(\.id))
        let awakeNames = Set(live.map { normalizeName($0.name) })

        var result = live
        for (id, cached) in cache where !liveIDs.contains(id) {
            guard let receiverKey = cached.receiverKey,
                  attachedReceiverKeys.contains(receiverKey) else { continue }
            if awakeNames.contains(normalizeName(cached.name)) { continue }

            var asleep = cached
            asleep.isAsleep = true
            if asleep.chargingState == .charging {
                asleep.chargingState = .discharging
            }
            result.append(asleep)
        }

        return result.sorted { lhs, rhs in
            let p0 = kindPriority(lhs.kind)
            let p1 = kindPriority(rhs.kind)
            if p0 != p1 { return p0 < p1 }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private static func normalizeName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func kindPriority(_ kind: PeripheralBattery.Kind) -> Int {
        switch kind {
        case .keyboard: return 0
        case .mouse: return 1
        case .trackpad: return 2
        case .headphones: return 3
        case .gamepad: return 4
        case .other: return 5
        }
    }

    // MARK: - IORegistry (Bluetooth / Apple)

    private func readIORegistryPeripherals() -> (devices: [PeripheralBattery], crossSourceKeys: Set<String>) {
        var seenKeys = Set<String>()
        var crossSourceKeys = Set<String>()
        var devices: [PeripheralBattery] = []
        let now = Date()

        for serviceClass in ["AppleDeviceManagementHIDEventService", "IOHIDDevice"] {
            var iter: io_iterator_t = 0
            guard let matching = IOServiceMatching(serviceClass),
                  IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iter) }

            while case let svc = IOIteratorNext(iter), svc != 0 {
                defer { IOObjectRelease(svc) }
                var propsRef: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(svc, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                      let props = propsRef?.takeRetainedValue() as? [String: Any] else {
                    continue
                }

                guard let rawPercent = props["BatteryPercent"] as? NSNumber else { continue }
                if CFGetTypeID(rawPercent) == CFBooleanGetTypeID() { continue }
                let percent = rawPercent.intValue
                guard (0...100).contains(percent) else { continue }

                let product = (props["Product"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let vid = (props["VendorID"] as? NSNumber)?.intValue ?? 0
                let pid = (props["ProductID"] as? NSNumber)?.intValue ?? 0
                let address = (props["DeviceAddress"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let serial = (props["SerialNumber"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let physID = (props["PhysicalDeviceUniqueID"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

                let dedupKey: String
                if !address.isEmpty {
                    dedupKey = "addr:\(address)"
                } else if !serial.isEmpty {
                    dedupKey = "ser:\(serial)"
                } else {
                    dedupKey = String(format: "vp:%04X:%04X:%@", vid, pid, product.lowercased())
                }
                guard seenKeys.insert(dedupKey).inserted else { continue }

                let transportStr = (props["Transport"] as? String ?? "").lowercased()
                let transport: PeripheralBattery.Transport
                if transportStr.contains("usb") {
                    transport = .usb
                } else {
                    transport = .bluetooth
                }

                let charging = parseIORegistryCharging(props)
                let usagePage = (props["PrimaryUsagePage"] as? NSNumber)?.intValue ?? 0
                let usage = (props["PrimaryUsage"] as? NSNumber)?.intValue ?? 0
                let kind = HIDSupport.inferKind(usagePage: usagePage, usage: usage, name: product)
                let displayName = product.isEmpty ? HIDSupport.genericName(for: kind) : product

                if !physID.isEmpty { crossSourceKeys.insert("id:\(physID)") }
                if !address.isEmpty { crossSourceKeys.insert("id:\(address)") }
                if vid != 0 || pid != 0 {
                    crossSourceKeys.insert(String(format: "vp:%04X:%04X:%@", vid, pid, product.lowercased()))
                }
                if !product.isEmpty {
                    crossSourceKeys.insert("name:\(kind.rawValue):\(product.lowercased())")
                }

                devices.append(PeripheralBattery(
                    id: "ioreg:\(dedupKey)",
                    name: displayName,
                    isGenericName: product.isEmpty,
                    kind: kind,
                    transport: transport,
                    percent: percent,
                    chargingState: charging,
                    voltageMillivolts: nil,
                    isAsleep: false,
                    updatedAt: now,
                    receiverKey: nil
                ))
            }
        }

        return (devices, crossSourceKeys)
    }

    // MARK: - IOKit Accessory Power Sources (BLE GATT Battery Service / AirPods)

    private typealias CopyPowerSourcesByTypeFn = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?

    private static let copyPowerSourcesByType: CopyPowerSourcesByTypeFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPSCopyPowerSourcesByType") else {
            return nil
        }
        return unsafeBitCast(sym, to: CopyPowerSourcesByTypeFn.self)
    }()

    private func readAccessoryPowerSources(excluding existingKeys: Set<String>) -> [PeripheralBattery] {
        // kIOPSSourceAll (0) returns internal + UPS + Accessory Source entries
        // (same source `pmset -g accps` reads, without requiring root).
        guard let copyFn = Self.copyPowerSourcesByType,
              let blob = copyFn(0)?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return []
        }

        let now = Date()
        var seenIDs = Set<String>()
        var devices: [PeripheralBattery] = []

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  let parsed = Self.parseAccessoryPowerSource(desc, now: now) else {
                continue
            }
            if parsed.part.isEmpty && !parsed.crossSourceKeys.isDisjoint(with: existingKeys) {
                continue
            }
            guard seenIDs.insert(parsed.device.id).inserted else { continue }
            devices.append(parsed.device)
        }

        return devices
    }

    struct ParsedAccessorySource {
        let device: PeripheralBattery
        let part: String
        let crossSourceKeys: Set<String>
    }

    static func parseAccessoryPowerSource(_ desc: [String: Any], now: Date = Date()) -> ParsedAccessorySource? {
        guard (desc["Type"] as? String) == "Accessory Source" else { return nil }
        guard let rawCurrent = desc["Current Capacity"] as? NSNumber,
              CFGetTypeID(rawCurrent) != CFBooleanGetTypeID() else {
            return nil
        }

        let current = rawCurrent.doubleValue
        let maxCapacity: Double
        if let rawMax = desc["Max Capacity"] as? NSNumber,
           CFGetTypeID(rawMax) != CFBooleanGetTypeID(),
           rawMax.doubleValue > 0 {
            maxCapacity = rawMax.doubleValue
        } else {
            maxCapacity = 100
        }

        let percent = maxCapacity == 100
            ? Int(current.rounded())
            : Int((current / maxCapacity * 100).rounded())
        guard (0...100).contains(percent) else { return nil }

        let rawName = (desc["Name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let part = (desc["Part Identifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let category = (desc["Accessory Category"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = inferAccessoryKind(category: category, name: rawName)

        let displayName: String
        if rawName.isEmpty {
            displayName = HIDSupport.genericName(for: kind)
        } else if !part.isEmpty && !rawName.lowercased().contains(part.lowercased()) {
            displayName = "\(rawName) (\(part))"
        } else {
            displayName = rawName
        }

        let transportStr = (desc["Transport Type"] as? String ?? "").lowercased()
        let transport: PeripheralBattery.Transport = transportStr.contains("usb") ? .usb : .bluetooth

        let charging: PeripheralBattery.ChargingState
        if let isCharged = desc["Is Charged"] as? Bool, isCharged {
            charging = .full
        } else if let isCharging = desc["Is Charging"] as? Bool {
            charging = isCharging ? (percent == 100 ? .full : .charging) : .discharging
        } else if let state = desc["Power Source State"] as? String {
            if state == "AC Power" {
                charging = percent == 100 ? .full : .charging
            } else if state == "Battery Power" {
                charging = .discharging
            } else {
                charging = .unknown
            }
        } else {
            charging = .unknown
        }

        let accessoryID = (desc["Accessory Identifier"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let vid = (desc["Vendor ID"] as? NSNumber)?.intValue ?? 0
        let pid = (desc["Product ID"] as? NSNumber)?.intValue ?? 0
        let partSuffix = part.isEmpty ? "" : ":\(part.lowercased())"

        let id: String
        if !accessoryID.isEmpty {
            id = "iops:\(accessoryID)\(partSuffix)"
        } else if vid != 0 || pid != 0 {
            id = String(format: "iops:vp:%04X:%04X:%@%@", vid, pid, rawName.lowercased(), partSuffix)
        } else if let psID = (desc["Power Source ID"] as? NSNumber)?.intValue {
            id = "iops:ps:\(psID)"
        } else {
            id = "iops:name:\(displayName.lowercased())"
        }

        var crossSourceKeys = Set<String>()
        if !accessoryID.isEmpty { crossSourceKeys.insert("id:\(accessoryID)") }
        if vid != 0 || pid != 0 {
            crossSourceKeys.insert(String(format: "vp:%04X:%04X:%@", vid, pid, rawName.lowercased()))
        }
        if !rawName.isEmpty {
            crossSourceKeys.insert("name:\(kind.rawValue):\(rawName.lowercased())")
        }

        let device = PeripheralBattery(
            id: id,
            name: displayName,
            isGenericName: rawName.isEmpty,
            kind: kind,
            transport: transport,
            percent: percent,
            chargingState: charging,
            voltageMillivolts: nil,
            isAsleep: false,
            updatedAt: now,
            receiverKey: nil
        )
        return ParsedAccessorySource(device: device, part: part, crossSourceKeys: crossSourceKeys)
    }

    private static func inferAccessoryKind(category: String, name: String) -> PeripheralBattery.Kind {
        let lower = category.lowercased()
        if lower.contains("keyboard") { return .keyboard }
        if lower.contains("mouse") { return .mouse }
        if lower.contains("trackpad") { return .trackpad }
        if lower.contains("headphone") || lower.contains("headset") || lower.contains("audio")
            || lower.contains("speaker") || lower.contains("airpods") || lower.contains("beats") {
            return .headphones
        }
        if lower.contains("game") || lower.contains("controller") { return .gamepad }
        return HIDSupport.inferKind(usagePage: 0, usage: 0, name: name)
    }

    private func parseIORegistryCharging(_ props: [String: Any]) -> PeripheralBattery.ChargingState {
        if let charging = props["BatteryCharging"] as? Bool {
            return charging ? .charging : .discharging
        }
        if let charging = props["IsCharging"] as? Bool {
            return charging ? .charging : .discharging
        }
        if let flags = (props["BatteryStatusFlags"] as? NSNumber)?.intValue {
            if (flags & 0x01) != 0 { return .charging }
            return .discharging
        }
        return .unknown
    }

    // MARK: - IOHIDManager Dispatch

    private struct HIDScanOutput {
        var devices: [PeripheralBattery] = []
        var attachedReceiverKeys = Set<String>()
        var needsInputMonitoring = false
        var blockedDevices: [String] = []
    }

    private func readHIDPeripherals() -> HIDScanOutput {
        var output = HIDScanOutput()
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(mgr, nil)
        // Intentionally ignore kIOReturnNotPermitted here: enumeration still
        // succeeds and isolated interfaces like Logitech 0xFF00 open cleanly.
        _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let devSet = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else {
            return output
        }

        let allDevices = Array(devSet)
        var siblingUsages: [Int: Set<HIDSupport.UsagePair>] = [:]
        for dev in allDevices {
            let vid = HIDSupport.intProp(dev, kIOHIDVendorIDKey) ?? 0
            let pid = HIDSupport.intProp(dev, kIOHIDProductIDKey) ?? 0
            let up = HIDSupport.intProp(dev, kIOHIDPrimaryUsagePageKey) ?? 0
            let u = HIDSupport.intProp(dev, kIOHIDPrimaryUsageKey) ?? 0
            let key = (vid << 16) | (pid & 0xFFFF)
            siblingUsages[key, default: []].insert(HIDSupport.UsagePair(usagePage: up, usage: u))
        }

        var handledCompx17Locations = Set<String>()
        var handledRazerLocations = Set<String>()
        var handledSteelSeriesLocations = Set<String>()

        for dev in allDevices {
            let vid = HIDSupport.intProp(dev, kIOHIDVendorIDKey) ?? 0
            let pid = HIDSupport.intProp(dev, kIOHIDProductIDKey) ?? 0
            let up = HIDSupport.intProp(dev, kIOHIDPrimaryUsagePageKey) ?? 0
            let maxOut = HIDSupport.intProp(dev, kIOHIDMaxOutputReportSizeKey) ?? 0
            let maxFeat = HIDSupport.intProp(dev, kIOHIDMaxFeatureReportSizeKey) ?? 0
            let product = HIDSupport.strProp(dev, kIOHIDProductKey)
            let usages = siblingUsages[(vid << 16) | (pid & 0xFFFF)] ?? []

            if vid == 0x046D && up == 0xFF00 {
                let receiverKey = String(format: "logi:%04X:%04X", vid, pid)
                let isReceiver = (pid & 0xFF00) == 0xC500
                if isReceiver {
                    output.attachedReceiverKeys.insert(receiverKey)
                }
                let found = LogitechReader.read(
                    dev, vid: vid, pid: pid, isReceiver: isReceiver,
                    receiverKey: isReceiver ? receiverKey : nil
                )
                output.devices.append(contentsOf: found)
            } else if (vid == 0x3554 || vid == 0x25A7) && up >= 0xFF00 {
                let receiverKey = String(format: "compx:%04X:%04X", vid, pid)
                let desc = HIDSupport.dataProp(dev, kIOHIDReportDescriptorKey)
                let hasReport08 = HIDSupport.reportDescriptorContainsReportID(desc, reportID: 0x08)
                let isMouse17B = hasReport08 || maxOut == 17 || maxFeat == 17

                if isMouse17B {
                    let locKey = HIDSupport.deviceLocationKey(vid: vid, pid: pid, dev: dev)
                    guard !handledCompx17Locations.contains(locKey) else { continue }
                    output.attachedReceiverKeys.insert(receiverKey)
                    let kind = HIDSupport.inferKind(usages: usages, name: product)
                    let res = CompxReader.readMouse17B(
                        dev, vid: vid, pid: pid, kind: kind, receiverKey: receiverKey
                    )
                    if let device = res.device {
                        output.devices.append(device)
                        handledCompx17Locations.insert(locKey)
                    } else if res.notPermitted {
                        output.needsInputMonitoring = true
                        output.blockedDevices.append(res.displayName)
                        handledCompx17Locations.insert(locKey)
                    }
                } else if up == 0xFF02 && maxOut >= 20 {
                    output.attachedReceiverKeys.insert(receiverKey)
                    let kind = HIDSupport.inferKind(usages: usages, name: product)
                    let res = CompxReader.readKeyboard20B(
                        dev, vid: vid, pid: pid, kind: kind, receiverKey: receiverKey
                    )
                    if let device = res.device {
                        output.devices.append(device)
                    }
                    if res.notPermitted {
                        output.needsInputMonitoring = true
                        output.blockedDevices.append(res.displayName)
                    }
                }
            } else if vid == 0x1532 && (maxFeat == 90 || maxFeat == 91) {
                let locKey = HIDSupport.deviceLocationKey(vid: vid, pid: pid, dev: dev)
                guard !handledRazerLocations.contains(locKey) else { continue }
                let lower = product.lowercased()
                let isWireless = lower.contains("wireless") || lower.contains("dongle") || lower.contains("hyperpolling")
                let receiverKey: String? = isWireless ? String(format: "razer:%04X:%04X", vid, pid) : nil
                if let receiverKey { output.attachedReceiverKeys.insert(receiverKey) }

                let kind = HIDSupport.inferKind(usages: usages, name: product)
                let res = RazerReader.read(dev, vid: vid, pid: pid, kind: kind, receiverKey: receiverKey)
                if let device = res.device {
                    output.devices.append(device)
                    handledRazerLocations.insert(locKey)
                } else if res.notPermitted {
                    output.needsInputMonitoring = true
                    output.blockedDevices.append(res.displayName)
                    handledRazerLocations.insert(locKey)
                }
            } else if vid == 0x1038 && up >= 0xFF00 && maxOut >= 32 {
                let locKey = HIDSupport.deviceLocationKey(vid: vid, pid: pid, dev: dev)
                guard !handledSteelSeriesLocations.contains(locKey) else { continue }
                let lower = product.lowercased()
                let isWireless = lower.contains("wireless") || lower.contains("dongle")
                let receiverKey: String? = isWireless ? String(format: "steelseries:%04X:%04X", vid, pid) : nil
                if let receiverKey { output.attachedReceiverKeys.insert(receiverKey) }

                let kind = HIDSupport.inferKind(usages: usages, name: product)
                let res = SteelSeriesReader.read(dev, vid: vid, pid: pid, kind: kind, receiverKey: receiverKey)
                if let device = res.device {
                    output.devices.append(device)
                    handledSteelSeriesLocations.insert(locKey)
                } else if res.notPermitted {
                    output.needsInputMonitoring = true
                    output.blockedDevices.append(res.displayName)
                    handledSteelSeriesLocations.insert(locKey)
                }
            }
        }

        return output
    }
}
