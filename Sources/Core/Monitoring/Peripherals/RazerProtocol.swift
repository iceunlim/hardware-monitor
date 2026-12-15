import Foundation
import IOKit
import IOKit.hid

enum RazerReader {
    private static func transact(dev: IOHIDDevice, request: [UInt8], reportLength: Int) -> [UInt8]? {
        let len = max(90, reportLength)
        let sendBytes: [UInt8]
        let reportID: CFIndex = 0
        if len == 91 {
            sendBytes = [0x00] + Array(request.prefix(90))
        } else {
            sendBytes = Array(request.prefix(90))
        }

        let setKr = sendBytes.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, reportID, base, sendBytes.count)
        }
        guard setKr == kIOReturnSuccess else { return nil }

        for _ in 0..<2 {
            usleep(25_000)
            var reply = [UInt8](repeating: 0, count: len)
            var replyLen: CFIndex = reply.count
            let getKr = reply.withUnsafeMutableBytes { ptr -> IOReturn in
                guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return kIOReturnBadArgument
                }
                return IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, reportID, base, &replyLen)
            }
            guard getKr == kIOReturnSuccess else { return nil }

            var frame = Array(reply.prefix(replyLen))
            if frame.count == 91, frame[0] == 0x00 {
                frame = Array(frame.dropFirst())
            }
            guard frame.count >= 90 else { return nil }
            if frame[0] == 0x01 {
                // RAZER_CMD_BUSY: wait briefly and re-read
                continue
            }
            return frame
        }
        return nil
    }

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
        defer { IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone)) }

        let maxFeat = HIDSupport.intProp(dev, kIOHIDMaxFeatureReportSizeKey) ?? 90
        let reportLength = maxFeat == 91 ? 91 : 90

        var batteryPercent: Int?
        var activeTransactionID: UInt8?

        for txID in [UInt8(0x1F), UInt8(0x3F), UInt8(0xFF)] {
            let req = RazerParser.makeReadReport(transactionID: txID, commandClass: 0x07, commandID: 0x80)
            if let reply = transact(dev: dev, request: req, reportLength: reportLength),
               let pct = RazerParser.parseBatteryLevelReply(reply) {
                batteryPercent = pct
                activeTransactionID = txID
                break
            }
        }

        guard let percent = batteryPercent, let txID = activeTransactionID else {
            return (nil, false, resolvedName)
        }

        var charging: PeripheralBattery.ChargingState = .unknown
        let chargeReq = RazerParser.makeReadReport(transactionID: txID, commandClass: 0x07, commandID: 0x84)
        if let chargeReply = transact(dev: dev, request: chargeReq, reportLength: reportLength),
           let parsedCharging = RazerParser.parseChargingStatusReply(chargeReply, percent: percent) {
            charging = parsedCharging
        }

        let lower = rawProduct.lowercased()
        let isWireless = lower.contains("wireless") || lower.contains("dongle") || lower.contains("hyperpolling")
        let devID = String(format: "razer:%04X:%04X", vid, pid)

        let device = PeripheralBattery(
            id: devID,
            name: resolvedName,
            isGenericName: isGeneric,
            kind: kind,
            transport: isWireless ? .wireless24G : .usb,
            percent: percent,
            chargingState: charging,
            voltageMillivolts: nil,
            isAsleep: false,
            updatedAt: Date(),
            receiverKey: receiverKey
        )
        return (device, false, resolvedName)
    }
}

/// 90-byte OpenRazer / `librazermacos` feature report protocol (`VID 0x1532`).
enum RazerParser {
    static func computeCRC(_ report: [UInt8]) -> UInt8 {
        guard report.count >= 90 else { return 0 }
        var crc: UInt8 = 0
        for i in 2...87 {
            crc ^= report[i]
        }
        return crc
    }

    static func makeReadReport(
        transactionID: UInt8,
        commandClass: UInt8,
        commandID: UInt8,
        dataSize: UInt8 = 0x02
    ) -> [UInt8] {
        var report = [UInt8](repeating: 0, count: 90)
        report[0] = 0x00
        report[1] = transactionID
        report[5] = dataSize
        report[6] = commandClass
        report[7] = commandID
        report[88] = computeCRC(report)
        report[89] = 0x00
        return report
    }

    static func parseBatteryLevelReply(_ reply: [UInt8]) -> Int? {
        guard reply.count >= 90,
              reply[0] == 0x02,
              reply[6] == 0x07,
              reply[7] == 0x80,
              computeCRC(reply) == reply[88] else {
            return nil
        }
        let raw = reply[9]
        guard raw > 0 else { return nil }
        return min(100, max(1, Int((Double(raw) * 100.0 / 255.0).rounded())))
    }

    static func parseChargingStatusReply(
        _ reply: [UInt8],
        percent: Int
    ) -> PeripheralBattery.ChargingState? {
        guard reply.count >= 90,
              reply[0] == 0x02,
              reply[6] == 0x07,
              reply[7] == 0x84,
              computeCRC(reply) == reply[88] else {
            return nil
        }
        if reply[9] == 0 {
            return .discharging
        }
        return percent >= 100 ? .full : .charging
    }
}
