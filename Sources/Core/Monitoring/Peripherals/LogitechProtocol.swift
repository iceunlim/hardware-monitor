import Foundation
import IOKit
import IOKit.hid

enum LogitechReader {
    private static func sendRequest(
        dev: IOHIDDevice,
        ctx: HIDReportContext,
        payload: [UInt8],
        devIdx: UInt8,
        expectedFeatureIdx: UInt8,
        expectedFuncNibble: UInt8,
        timeoutMs: Int = 250
    ) -> [UInt8]? {
        guard !payload.isEmpty else { return nil }
        let startIndex = ctx.reports.count
        let kr = payload.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(payload[0]), base, payload.count)
        }
        guard kr == kIOReturnSuccess else { return nil }

        var matched: [UInt8]?
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        HIDSupport.pumpRunLoop(until: deadline) {
            if ctx.reports.count > startIndex {
                for i in startIndex..<ctx.reports.count {
                    let r = ctx.reports[i]
                    guard r.count >= 4, (r[0] == 0x10 || r[0] == 0x11), r[1] == devIdx else { continue }
                    if r[2] == 0x8F || r[2] == 0xFF {
                        matched = r
                        return true
                    }
                    if r[2] == expectedFeatureIdx && (r[3] >> 4) == expectedFuncNibble {
                        matched = r
                        return true
                    }
                }
            }
            return false
        }
        return matched
    }

    static func read(
        _ dev: IOHIDDevice,
        vid: Int,
        pid: Int,
        isReceiver: Bool,
        receiverKey: String?
    ) -> [PeripheralBattery] {
        guard IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            return []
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

        let devIndices: [UInt8] = isReceiver ? [1, 2, 3, 4, 5, 6] : [0xFF, 0x01]
        let productFallback = HIDSupport.strProp(dev, kIOHIDProductKey)
        let now = Date()
        var found: [PeripheralBattery] = []

        for devIdx in devIndices {
            let ping: [UInt8] = [0x10, devIdx, 0x00, 0x1A, 0x00, 0x00, 0xAA]
            guard let pingReply = sendRequest(
                dev: dev, ctx: ctx, payload: ping, devIdx: devIdx,
                expectedFeatureIdx: 0x00, expectedFuncNibble: 0x01
            ), pingReply.count >= 6, pingReply[2] == 0x00 else {
                continue
            }

            func getFeatureIndex(_ featureID: UInt16) -> UInt8 {
                let hi = UInt8((featureID >> 8) & 0xFF)
                let lo = UInt8(featureID & 0xFF)
                let req: [UInt8] = [0x10, devIdx, 0x00, 0x0A, hi, lo, 0x00]
                guard let r = sendRequest(
                    dev: dev, ctx: ctx, payload: req, devIdx: devIdx,
                    expectedFeatureIdx: 0x00, expectedFuncNibble: 0x00
                ), r.count >= 5, r[2] == 0x00 else {
                    return 0
                }
                return r[4]
            }

            var name = productFallback.isEmpty ? "Logitech Device" : productFallback
            var hidppType: UInt8?

            let nameFeat = getFeatureIndex(0x0005)
            if nameFeat != 0 {
                let lenReq: [UInt8] = [0x10, devIdx, nameFeat, 0x0A, 0, 0, 0]
                if let lr = sendRequest(
                    dev: dev, ctx: ctx, payload: lenReq, devIdx: devIdx,
                    expectedFeatureIdx: nameFeat, expectedFuncNibble: 0x00
                ), lr.count >= 5, lr[2] == nameFeat {
                    let nameLen = min(Int(lr[4]), 64)
                    var nameBytes: [UInt8] = []
                    var offset = 0
                    while offset < nameLen {
                        let chunkReq: [UInt8] = [0x10, devIdx, nameFeat, 0x1A, UInt8(offset), 0, 0]
                        guard let cr = sendRequest(
                            dev: dev, ctx: ctx, payload: chunkReq, devIdx: devIdx,
                            expectedFeatureIdx: nameFeat, expectedFuncNibble: 0x01
                        ), cr.count > 4, cr[2] == nameFeat else {
                            break
                        }
                        let chunk = Array(cr[4...])
                        if chunk.isEmpty { break }
                        nameBytes.append(contentsOf: chunk)
                        offset += chunk.count
                    }
                    if let decoded = String(bytes: Array(nameBytes.prefix(nameLen)), encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines), !decoded.isEmpty {
                        name = decoded
                    }
                }

                let typeReq: [UInt8] = [0x10, devIdx, nameFeat, 0x2A, 0, 0, 0]
                if let tr = sendRequest(
                    dev: dev, ctx: ctx, payload: typeReq, devIdx: devIdx,
                    expectedFeatureIdx: nameFeat, expectedFuncNibble: 0x02
                ), tr.count >= 5, tr[2] == nameFeat {
                    hidppType = tr[4]
                }
            }

            var percent: Int?
            var voltageMV: Int?
            var charging: PeripheralBattery.ChargingState = .unknown

            let unifiedFeat = getFeatureIndex(0x1004)
            if unifiedFeat != 0,
               let r = sendRequest(
                dev: dev, ctx: ctx, payload: [0x10, devIdx, unifiedFeat, 0x1A, 0, 0, 0],
                devIdx: devIdx, expectedFeatureIdx: unifiedFeat, expectedFuncNibble: 0x01
               ), r[2] == unifiedFeat,
               let parsed = LogitechParser.parseUnifiedBattery(reply: r) {
                percent = parsed.percent
                charging = parsed.charging
            } else {
                let voltageFeat = getFeatureIndex(0x1001)
                if voltageFeat != 0,
                   let r = sendRequest(
                    dev: dev, ctx: ctx, payload: [0x10, devIdx, voltageFeat, 0x0A, 0, 0, 0],
                    devIdx: devIdx, expectedFeatureIdx: voltageFeat, expectedFuncNibble: 0x00
                   ), r[2] == voltageFeat,
                   let parsed = LogitechParser.parseBatteryVoltage(reply: r) {
                    percent = parsed.percent
                    voltageMV = parsed.voltageMV
                    charging = parsed.charging
                } else {
                    let statusFeat = getFeatureIndex(0x1000)
                    if statusFeat != 0,
                       let r = sendRequest(
                        dev: dev, ctx: ctx, payload: [0x10, devIdx, statusFeat, 0x0A, 0, 0, 0],
                        devIdx: devIdx, expectedFeatureIdx: statusFeat, expectedFuncNibble: 0x00
                       ), r[2] == statusFeat,
                       let parsed = LogitechParser.parseBatteryStatus(reply: r) {
                        percent = parsed.percent
                        charging = parsed.charging
                    }
                }
            }

            guard let percent else { continue }

            let kind = LogitechParser.deviceKind(hidppType: hidppType, name: name)
            let devID = String(format: "logi:%04X:%04X:%d", vid, pid, devIdx)

            found.append(PeripheralBattery(
                id: devID,
                name: name,
                isGenericName: false,
                kind: kind,
                transport: isReceiver ? .wireless24G : .usb,
                percent: percent,
                chargingState: charging,
                voltageMillivolts: voltageMV,
                isAsleep: false,
                updatedAt: now,
                receiverKey: receiverKey
            ))

            if !isReceiver {
                break
            }
        }

        return found
    }
}

enum LogitechParser {
    private static let voltageLUT: [(mv: Int, pct: Int)] = [
        (4186, 100),
        (4067, 90),
        (3989, 80),
        (3922, 70),
        (3859, 60),
        (3811, 50),
        (3778, 40),
        (3751, 30),
        (3717, 20),
        (3671, 10),
        (3500, 0),
    ]

    static func voltageToPercent(_ millivolts: Int) -> Int {
        if millivolts >= voltageLUT[0].mv { return 100 }
        if millivolts <= voltageLUT[voltageLUT.count - 1].mv { return 0 }

        for i in 0..<(voltageLUT.count - 1) {
            let hi = voltageLUT[i]
            let lo = voltageLUT[i + 1]
            if millivolts >= lo.mv {
                let spanMV = hi.mv - lo.mv
                let spanPct = hi.pct - lo.pct
                let interpolated = Double(lo.pct) + Double(millivolts - lo.mv) * Double(spanPct) / Double(spanMV)
                return min(100, max(0, Int(interpolated.rounded())))
            }
        }
        return 0
    }

    static func parseBatteryVoltage(
        reply: [UInt8]
    ) -> (percent: Int, voltageMV: Int, charging: PeripheralBattery.ChargingState)? {
        guard reply.count >= 7 else { return nil }
        let voltageMV = Int((UInt16(reply[4]) << 8) | UInt16(reply[5]))
        let flags = reply[6]

        let charging: PeripheralBattery.ChargingState
        if (flags & 0x80) != 0 {
            switch flags & 0x07 {
            case 1: charging = .full
            case 2: charging = .discharging
            case 3: charging = .unknown
            default: charging = .charging
            }
        } else {
            charging = .discharging
        }

        let percent = charging == .full ? 100 : voltageToPercent(voltageMV)
        return (percent, voltageMV, charging)
    }

    static func parseUnifiedBattery(
        reply: [UInt8]
    ) -> (percent: Int, charging: PeripheralBattery.ChargingState)? {
        guard reply.count >= 7 else { return nil }
        let rawSoc = Int(reply[4])
        let levelMask = reply[5]
        let percent: Int
        if (1...100).contains(rawSoc) {
            percent = rawSoc
        } else if (levelMask & 0x08) != 0 {
            percent = 90
        } else if (levelMask & 0x04) != 0 {
            percent = 50
        } else if (levelMask & 0x02) != 0 {
            percent = 20
        } else if (levelMask & 0x01) != 0 {
            percent = 5
        } else {
            return nil
        }

        let charging: PeripheralBattery.ChargingState
        switch reply[6] {
        case 0: charging = .discharging
        case 1, 2: charging = .charging
        case 3: charging = .full
        default: charging = .unknown
        }

        return (percent, charging)
    }

    static func parseBatteryStatus(
        reply: [UInt8]
    ) -> (percent: Int, charging: PeripheralBattery.ChargingState)? {
        guard reply.count >= 7 else { return nil }
        let level = Int(reply[4])
        guard (0...100).contains(level) else { return nil }

        let charging: PeripheralBattery.ChargingState
        switch reply[6] {
        case 0: charging = .discharging
        case 1, 2, 4: charging = .charging
        case 3: charging = .full
        default: charging = .unknown
        }
        return (level, charging)
    }

    static func deviceKind(hidppType: UInt8? = nil, name: String) -> PeripheralBattery.Kind {
        if let hidppType {
            switch hidppType {
            case 0, 2: return .keyboard
            case 3, 5: return .mouse
            case 4: return .trackpad
            case 8: return .headphones
            default: break
            }
        }
        return HIDSupport.inferKind(usagePage: 0, usage: 0, name: name)
    }
}
