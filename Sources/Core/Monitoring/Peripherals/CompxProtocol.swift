import Foundation
import IOKit
import IOKit.hid

enum CompxReader {
    static func readKeyboard20B(
        _ dev: IOHIDDevice,
        vid: Int,
        pid: Int,
        kind: PeripheralBattery.Kind,
        receiverKey: String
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

        let query = CompxParser.batteryQueryPacket()
        let startIdx = ctx.reports.count
        let kr = query.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0x13, base, query.count)
        }
        guard kr == kIOReturnSuccess else {
            return (nil, false, resolvedName)
        }

        var parsedResult: (percent: Int, charging: PeripheralBattery.ChargingState)?
        let deadline = Date().addingTimeInterval(0.6)
        HIDSupport.pumpRunLoop(until: deadline) {
            if ctx.reports.count > startIdx {
                for i in startIdx..<ctx.reports.count {
                    if let parsed = CompxParser.parseBatteryReply(ctx.reports[i]) {
                        parsedResult = parsed
                        return true
                    }
                }
            }
            return false
        }

        guard let parsedResult else {
            return (nil, false, resolvedName)
        }

        let device = PeripheralBattery(
            id: receiverKey,
            name: resolvedName,
            isGenericName: isGeneric,
            kind: kind,
            transport: .wireless24G,
            percent: parsedResult.percent,
            chargingState: parsedResult.charging,
            voltageMillivolts: nil,
            isAsleep: false,
            updatedAt: Date(),
            receiverKey: receiverKey
        )
        return (device, false, resolvedName)
    }

    static func readMouse17B(
        _ dev: IOHIDDevice,
        vid: Int,
        pid: Int,
        kind: PeripheralBattery.Kind,
        receiverKey: String
    ) -> (device: PeripheralBattery?, notPermitted: Bool, displayName: String) {
        let rawProduct = HIDSupport.strProp(dev, kIOHIDProductKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isGeneric = HIDSupport.isGenericReceiverName(rawProduct)
        let resolvedKind: PeripheralBattery.Kind = kind == .other ? .mouse : kind
        let resolvedName = isGeneric ? HIDSupport.genericName(for: resolvedKind) : rawProduct

        let openKr = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        if openKr == kIOReturnNotPermitted {
            return (nil, true, resolvedName)
        }
        guard openKr == kIOReturnSuccess else {
            return (nil, false, resolvedName)
        }

        let maxOut = HIDSupport.intProp(dev, kIOHIDMaxOutputReportSizeKey) ?? 0
        let maxFeat = HIDSupport.intProp(dev, kIOHIDMaxFeatureReportSizeKey) ?? 0
        let query = CompxMouseParser.batteryQueryPacket()
        var parsedResult: (percent: Int, charging: PeripheralBattery.ChargingState, voltageMV: Int?)?

        if maxOut >= 17 {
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

            let startIdx = ctx.reports.count
            let kr = query.withUnsafeBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0x08, base, query.count)
            }
            if kr == kIOReturnSuccess {
                let deadline = Date().addingTimeInterval(0.6)
                HIDSupport.pumpRunLoop(until: deadline) {
                    if ctx.reports.count > startIdx {
                        for i in startIdx..<ctx.reports.count {
                            if let parsed = CompxMouseParser.parseBatteryReply(ctx.reports[i]) {
                                parsedResult = parsed
                                return true
                            }
                        }
                    }
                    return false
                }
            }
        } else if maxFeat >= 17 {
            defer { IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone)) }

            let setKr = query.withUnsafeBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 0x08, base, query.count)
            }
            if setKr == kIOReturnSuccess {
                usleep(30_000)
                var reply = [UInt8](repeating: 0, count: 17)
                var replyLen: CFIndex = reply.count
                let getKr = reply.withUnsafeMutableBytes { ptr -> IOReturn in
                    guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return kIOReturnBadArgument
                    }
                    return IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, 0x08, base, &replyLen)
                }
                if getKr == kIOReturnSuccess, replyLen >= 17 {
                    parsedResult = CompxMouseParser.parseBatteryReply(Array(reply.prefix(replyLen)))
                }
            }
        } else {
            IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        guard let parsedResult else {
            return (nil, false, resolvedName)
        }

        let isWired = rawProduct.lowercased().contains("wired")
        let device = PeripheralBattery(
            id: receiverKey,
            name: resolvedName,
            isGenericName: isGeneric,
            kind: resolvedKind,
            transport: isWired ? .usb : .wireless24G,
            percent: parsedResult.percent,
            chargingState: parsedResult.charging,
            voltageMillivolts: parsedResult.voltageMV,
            isAsleep: false,
            updatedAt: Date(),
            receiverKey: receiverKey
        )
        return (device, false, resolvedName)
    }
}

/// 20-byte `0x13 / 0x4A` protocol used by LEOBOG / AULA / MCHOSE 2.4G keyboards.
enum CompxParser {
    static func batteryQueryPacket() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 20)
        bytes[0] = 0x13
        bytes[1] = 0x4A
        bytes[19] = bytes[0..<19].reduce(0, &+)
        return bytes
    }

    static func parseBatteryReply(
        _ bytes: [UInt8]
    ) -> (percent: Int, charging: PeripheralBattery.ChargingState)? {
        guard bytes.count >= 20, bytes[0] == 0x13, (bytes[1] & 0x7F) == 0x4A else {
            return nil
        }
        let expectedChecksum = bytes[0..<19].reduce(UInt8(0), &+)
        guard expectedChecksum == bytes[19] else {
            return nil
        }
        let percent = Int(bytes[5])
        guard (1...100).contains(percent) else {
            return nil
        }

        let stateFlag = bytes[6]
        let charging: PeripheralBattery.ChargingState
        if (stateFlag & 0x10) != 0 || stateFlag == 0x02 {
            charging = .charging
        } else if stateFlag == 0x01 {
            charging = .discharging
        } else {
            charging = .unknown
        }
        return (percent, charging)
    }
}

/// 17-byte `0x08 / 0x04` protocol used by VGN / ATK / VXE / Kysona / Darmoshark 2.4G mice.
enum CompxMouseParser {
    static func batteryQueryPacket() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 17)
        bytes[0] = 0x08
        bytes[1] = 0x04
        bytes[16] = (0x55 as UInt8) &- bytes[0..<16].reduce(0, &+)
        return bytes
    }

    static func parseBatteryReply(
        _ bytes: [UInt8]
    ) -> (percent: Int, charging: PeripheralBattery.ChargingState, voltageMV: Int?)? {
        guard bytes.count >= 17,
              (bytes[0] == 0x08 || bytes[0] == 0x09),
              bytes[1] == 0x04 else {
            return nil
        }
        let sum = bytes[0..<16].reduce(UInt8(0), &+) &+ bytes[16]
        guard sum == 0x55 else {
            return nil
        }
        // Disconnected/asleep dongles report 0 in connection status & battery bytes.
        guard !(bytes[5] == 0 && bytes[6] == 0) else {
            return nil
        }
        let percent = Int(bytes[6])
        guard (1...100).contains(percent) else {
            return nil
        }
        let charging: PeripheralBattery.ChargingState = bytes[7] != 0 ? .charging : .discharging
        let rawMV = Int((UInt16(bytes[8]) << 8) | UInt16(bytes[9]))
        let voltageMV = (2500...4500).contains(rawMV) ? rawMV : nil
        return (percent, charging, voltageMV)
    }
}
