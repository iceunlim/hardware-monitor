import Foundation
import IOKit
import IOKit.hid

final class HIDReportContext {
    var reports: [[UInt8]] = []
    let buffer: UnsafeMutablePointer<UInt8>
    let bufferSize = 64

    init() {
        buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    }

    deinit {
        buffer.deallocate()
    }
}

let hidInputCallback: IOHIDReportCallback = { context, _, _, _, _, report, reportLength in
    guard let context, reportLength > 0 else { return }
    let ctx = Unmanaged<HIDReportContext>.fromOpaque(context).takeUnretainedValue()
    let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
    ctx.reports.append(bytes)
}

enum HIDSupport {
    struct UsagePair: Hashable {
        let usagePage: Int
        let usage: Int
    }

    static func pumpRunLoop(until deadline: Date, stopWhen: () -> Bool) {
        while Date() < deadline {
            if stopWhen() { return }
            CFRunLoopRunInMode(.defaultMode, 0.015, true)
        }
    }

    static func intProp(_ dev: IOHIDDevice, _ key: String) -> Int? {
        guard let val = IOHIDDeviceGetProperty(dev, key as CFString) else { return nil }
        return (val as? NSNumber)?.intValue
    }

    static func strProp(_ dev: IOHIDDevice, _ key: String) -> String {
        guard let val = IOHIDDeviceGetProperty(dev, key as CFString) as? String else { return "" }
        return val
    }

    static func dataProp(_ dev: IOHIDDevice, _ key: String) -> Data? {
        IOHIDDeviceGetProperty(dev, key as CFString) as? Data
    }

    static func deviceLocationKey(vid: Int, pid: Int, dev: IOHIDDevice) -> String {
        let loc = intProp(dev, kIOHIDLocationIDKey) ?? 0
        return String(format: "%04X:%04X:%X", vid, pid, loc)
    }

    /// Walks USB HID report descriptor items to verify whether a Report ID
    /// global item (`0x85 <reportID>`) is declared without matching random
    /// payload bytes.
    static func reportDescriptorContainsReportID(_ descriptor: Data?, reportID: UInt8) -> Bool {
        guard let descriptor, !descriptor.isEmpty else { return false }
        let bytes = [UInt8](descriptor)
        var i = 0
        while i < bytes.count {
            let prefix = bytes[i]
            if prefix == 0xFE {
                guard i + 1 < bytes.count else { break }
                let len = Int(bytes[i + 1])
                i += 3 + len
                continue
            }
            let sizeCode = prefix & 0x03
            let payloadLen = sizeCode == 3 ? 4 : Int(sizeCode)
            if prefix == 0x85, payloadLen == 1, i + 1 < bytes.count, bytes[i + 1] == reportID {
                return true
            }
            i += 1 + payloadLen
        }
        return false
    }

    static func isGenericReceiverName(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        return lower == "2.4g wireless receiver"
            || lower == "usb receiver"
            || lower == "wireless receiver"
            || lower == "2.4g receiver"
    }

    static func genericName(for kind: PeripheralBattery.Kind) -> String {
        switch kind {
        case .keyboard: return "2.4G Wireless Keyboard"
        case .mouse: return "2.4G Wireless Mouse"
        case .trackpad: return "2.4G Wireless Trackpad"
        case .headphones: return "Wireless Headphones"
        case .gamepad: return "Wireless Gamepad"
        case .other: return "2.4G Wireless Device"
        }
    }

    static func inferKind(usages: Set<UsagePair>, name: String) -> PeripheralBattery.Kind {
        let lower = name.lowercased()
        // Prefer explicit product name hints when a receiver bundles both keyboard
        // and mouse collections in its descriptor.
        if lower.contains("mouse") || lower.contains("viper") || lower.contains("deathadder")
            || lower.contains("basilisk") || lower.contains("cobra") || lower.contains("aerox")
            || lower.contains("rival") || lower.contains("dragonfly") {
            return .mouse
        }
        if lower.contains("keyboard") || lower.contains("blackwidow") || lower.contains("huntsman")
            || lower.contains("deathstalker") || lower.contains("apex") {
            return .keyboard
        }
        if usages.contains(UsagePair(usagePage: 0x01, usage: 0x06)) { return .keyboard }
        if usages.contains(UsagePair(usagePage: 0x01, usage: 0x02)) { return .mouse }
        return inferKind(usagePage: 0, usage: 0, name: name)
    }

    static func inferKind(usagePage: Int, usage: Int, name: String) -> PeripheralBattery.Kind {
        if usagePage == 0x01 {
            if usage == 0x06 || usage == 0x07 { return .keyboard }
            if usage == 0x02 { return .mouse }
            if usage == 0x04 || usage == 0x05 { return .gamepad }
        }
        let lower = name.lowercased()
        if lower.contains("trackpad") { return .trackpad }
        if lower.contains("mouse") || lower.contains("viper") || lower.contains("deathadder")
            || lower.contains("basilisk") || lower.contains("cobra") || lower.contains("aerox")
            || lower.contains("rival") {
            return .mouse
        }
        if lower.contains("keyboard") || lower.contains("blackwidow") || lower.contains("huntsman")
            || lower.contains("deathstalker") || lower.contains("apex") {
            return .keyboard
        }
        if lower.contains("airpods") || lower.contains("headphone") || lower.contains("headset")
            || lower.contains("arctis") || lower.contains("barracuda") || lower.contains("blackshark") {
            return .headphones
        }
        if lower.contains("controller") || lower.contains("gamepad") || lower.contains("wolverine") {
            return .gamepad
        }
        return .other
    }
}
