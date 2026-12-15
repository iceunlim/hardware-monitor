import Foundation
import IOKit
import IOKit.hid

enum SteelSeriesReader {
    static func read(
        _ dev: IOHIDDevice,
        vid: Int,
        pid: Int,
        kind: PeripheralBattery.Kind,
        receiverKey: String?
    ) -> (device: PeripheralBattery?, notPermitted: Bool, displayName: String) {
        let rawProduct = HIDSupport.strProp(dev, kIOHIDProductKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isGeneric = HIDSupport.isGenericReceiverName(rawProduct)
        let resolvedName = isGeneric ? HIDSupport.genericName(for: kind) : rawProduct

        let openKr = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        if openKr == kIOReturnNotPermitted {
            return (nil, true, resolvedName)
        }
        guard openKr == kIOReturnSuccess else {
            return (nil, false, resolvedName)
        }
        defer {
            IOHIDDeviceUnscheduleFromRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        let ctx = HIDReportContext()
        IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceRegisterInputReportCallback(
            dev,
            ctx.buffer,
            ctx.bufferSize,
            hidInputCallback,
            Unmanaged.passUnretained(ctx).toOpaque()
        )

        let maxOut = HIDSupport.intProp(dev, kIOHIDMaxOutputReportSizeKey) ?? 64
        let reportLength = maxOut == 65 ? 65 : 64
        var parsedResult: (percent: Int, charging: PeripheralBattery.ChargingState)?

        for cmd in [UInt8(0x92), UInt8(0xD2)] {
            let packet = SteelSeriesParser.batteryQueryPacket(command: cmd, reportLength: reportLength)
            let startIdx = ctx.reports.count
            let kr = packet.withUnsafeBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, base, packet.count)
            }
            guard kr == kIOReturnSuccess else { continue }

            let deadline = Date().addingTimeInterval(0.25)
            HIDSupport.pumpRunLoop(until: deadline) {
                if ctx.reports.count > startIdx {
                    for i in startIdx..<ctx.reports.count {
                        if let parsed = SteelSeriesParser.parseBatteryReply(ctx.reports[i], expectedCommand: cmd) {
                            parsedResult = parsed
                            return true
                        }
                    }
                }
                return false
            }
            if parsedResult != nil { break }
        }

        guard let parsedResult else {
            return (nil, false, resolvedName)
        }

        let lower = rawProduct.lowercased()
        let isWireless = lower.contains("wireless") || lower.contains("dongle")
        let devID = String(format: "steelseries:%04X:%04X", vid, pid)

        let device = PeripheralBattery(
            id: devID,
            name: resolvedName,
            isGenericName: isGeneric,
            kind: kind,
            transport: isWireless ? .wireless24G : .usb,
            percent: parsedResult.percent,
            chargingState: parsedResult.charging,
            voltageMillivolts: nil,
            isAsleep: false,
            updatedAt: Date(),
            receiverKey: receiverKey
        )
        return (device, false, resolvedName)
    }
}

/// 64/65-byte `0x92 / 0xD2` battery protocol used by SteelSeries Aerox / Rival / Prime (`VID 0x1038`).
enum SteelSeriesParser {
    static func batteryQueryPacket(command: UInt8, reportLength: Int = 64) -> [UInt8] {
        let len = max(2, reportLength)
        var bytes = [UInt8](repeating: 0, count: len)
        if len == 65 {
            bytes[0] = 0x00
            bytes[1] = command
        } else {
            bytes[0] = command
        }
        return bytes
    }

    static func parseBatteryReply(
        _ bytes: [UInt8],
        expectedCommand: UInt8
    ) -> (percent: Int, charging: PeripheralBattery.ChargingState)? {
        let rawByte: UInt8
        if bytes.count >= 2, bytes[0] == expectedCommand {
            rawByte = bytes[1]
        } else if bytes.count >= 3, bytes[0] == 0x00, bytes[1] == expectedCommand {
            rawByte = bytes[2]
        } else {
            return nil
        }

        let isCharging = (rawByte & 0x80) != 0
        let levelRaw = Int(rawByte & 0x7F)
        guard levelRaw >= 1, levelRaw <= 100 else {
            return nil
        }

        let percent = levelRaw <= 21
            ? min(100, max(0, (levelRaw - 1) * 5))
            : levelRaw
        let charging: PeripheralBattery.ChargingState = isCharging
            ? (percent >= 100 ? .full : .charging)
            : .discharging
        return (percent, charging)
    }
}
