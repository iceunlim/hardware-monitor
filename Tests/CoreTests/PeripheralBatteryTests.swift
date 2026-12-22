import XCTest
@testable import Core

final class PeripheralBatteryTests: XCTestCase {
    func testLogitechVoltageToPercentLUTAndClamping() {
        XCTAssertEqual(LogitechParser.voltageToPercent(4186), 100)
        XCTAssertEqual(LogitechParser.voltageToPercent(4300), 100)
        XCTAssertEqual(LogitechParser.voltageToPercent(3905), 67)
        XCTAssertEqual(LogitechParser.voltageToPercent(3500), 0)
        XCTAssertEqual(LogitechParser.voltageToPercent(3200), 0)
    }

    func testLogitechBatteryVoltageFlags() {
        // Live GPW capture: 3905 mV, flags = 0x00 (discharging)
        let discharging = LogitechParser.parseBatteryVoltage(reply: [0x11, 0x01, 0x06, 0x0A, 0x0F, 0x41, 0x00])
        XCTAssertEqual(discharging?.voltageMV, 3905)
        XCTAssertEqual(discharging?.percent, 67)
        XCTAssertEqual(discharging?.charging, .discharging)

        // Charging (flags = 0x80)
        let charging = LogitechParser.parseBatteryVoltage(reply: [0x11, 0x01, 0x06, 0x0A, 0x0F, 0x41, 0x80])
        XCTAssertEqual(charging?.percent, 67)
        XCTAssertEqual(charging?.charging, .charging)

        // Fast charging (flags = 0xC0)
        let fastCharging = LogitechParser.parseBatteryVoltage(reply: [0x11, 0x01, 0x06, 0x0A, 0x0F, 0x41, 0xC0])
        XCTAssertEqual(fastCharging?.charging, .charging)

        // Full (flags = 0x81)
        let full = LogitechParser.parseBatteryVoltage(reply: [0x11, 0x01, 0x06, 0x0A, 0x10, 0x00, 0x81])
        XCTAssertEqual(full?.percent, 100)
        XCTAssertEqual(full?.charging, .full)
    }

    func testLogitechUnifiedBatteryParsing() {
        let exact = LogitechParser.parseUnifiedBattery(reply: [0x11, 0x01, 0x05, 0x1A, 84, 0x08, 0x00])
        XCTAssertEqual(exact?.percent, 84)
        XCTAssertEqual(exact?.charging, .discharging)

        let fallbackHigh = LogitechParser.parseUnifiedBattery(reply: [0x11, 0x01, 0x05, 0x1A, 0, 0x08, 0x01])
        XCTAssertEqual(fallbackHigh?.percent, 90)
        XCTAssertEqual(fallbackHigh?.charging, .charging)

        let fallbackLow = LogitechParser.parseUnifiedBattery(reply: [0x11, 0x01, 0x05, 0x1A, 0, 0x02, 0x02])
        XCTAssertEqual(fallbackLow?.percent, 20)
        XCTAssertEqual(fallbackLow?.charging, .charging)

        let full = LogitechParser.parseUnifiedBattery(reply: [0x11, 0x01, 0x05, 0x1A, 100, 0x08, 0x03])
        XCTAssertEqual(full?.percent, 100)
        XCTAssertEqual(full?.charging, .full)
    }

    func testLogitechBatteryStatusParsing() {
        let parsed = LogitechParser.parseBatteryStatus(reply: [0x11, 0x01, 0x04, 0x0A, 45, 30, 0x01])
        XCTAssertEqual(parsed?.percent, 45)
        XCTAssertEqual(parsed?.charging, .charging)

        let full = LogitechParser.parseBatteryStatus(reply: [0x11, 0x01, 0x04, 0x0A, 100, 90, 0x03])
        XCTAssertEqual(full?.percent, 100)
        XCTAssertEqual(full?.charging, .full)
    }

    func testCompxQueryAndReplyParsing() {
        let query = CompxParser.batteryQueryPacket()
        XCTAssertEqual(query.count, 20)
        XCTAssertEqual(query[0], 0x13)
        XCTAssertEqual(query[1], 0x4A)
        XCTAssertEqual(query[19], 0x5D)

        // Live capture from LEOBOG Hi98 Pro: 13 4A 01 00 02 61 01 00 ... 00 C2 -> 97%, discharging
        let liveReply: [UInt8] = [
            0x13, 0x4A, 0x01, 0x00, 0x02, 0x61, 0x01, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xC2,
        ]
        let parsedLive = CompxParser.parseBatteryReply(liveReply)
        XCTAssertEqual(parsedLive?.percent, 97)
        XCTAssertEqual(parsedLive?.charging, .discharging)

        // Charging frame (byte 6 = 0x10; checksum = 0x13+0x4A+0x01+0x02+0x61+0x10 = 0xD1)
        var chargingReply = liveReply
        chargingReply[6] = 0x10
        chargingReply[19] = chargingReply[0..<19].reduce(0, &+)
        let parsedCharging = CompxParser.parseBatteryReply(chargingReply)
        XCTAssertEqual(parsedCharging?.percent, 97)
        XCTAssertEqual(parsedCharging?.charging, .charging)

        // Corrupted checksum is rejected
        var badChecksum = liveReply
        badChecksum[19] ^= 0xFF
        XCTAssertNil(CompxParser.parseBatteryReply(badChecksum))
    }

    func testCacheMergeSleepAndWiredDeduplication() {
        var cache: [String: PeripheralBattery] = [:]
        let gpwWireless = PeripheralBattery(
            id: "logi:046D:C539:1",
            name: "G Pro Wireless Gaming Mouse",
            kind: .mouse,
            transport: .wireless24G,
            percent: 67,
            chargingState: .charging,
            receiverKey: "logi:046D:C539"
        )
        let keyboard = PeripheralBattery(
            id: "compx:3554:FA09",
            name: "2.4G Wireless Keyboard",
            isGenericName: true,
            kind: .keyboard,
            transport: .wireless24G,
            percent: 97,
            chargingState: .discharging,
            receiverKey: "compx:3554:FA09"
        )

        let initial = PeripheralBatteryReader.deduplicateAndMerge(
            live: [gpwWireless, keyboard],
            attachedReceiverKeys: ["logi:046D:C539", "compx:3554:FA09"],
            cache: &cache
        )
        XCTAssertEqual(initial.map(\.id), ["compx:3554:FA09", "logi:046D:C539:1"])
        XCTAssertFalse(initial[1].isAsleep)

        // Both dongles stay plugged in, GPW goes to sleep -> preserved with isAsleep=true and charging reset to discharging
        let sleeping = PeripheralBatteryReader.deduplicateAndMerge(
            live: [keyboard],
            attachedReceiverKeys: ["logi:046D:C539", "compx:3554:FA09"],
            cache: &cache
        )
        XCTAssertEqual(sleeping.count, 2)
        let asleepGPW = sleeping.first { $0.id == "logi:046D:C539:1" }
        XCTAssertEqual(asleepGPW?.isAsleep, true)
        XCTAssertEqual(asleepGPW?.chargingState, .discharging)

        // User plugs GPW into USB cable while receiver stays plugged in -> wired entry suppresses sleeping wireless duplicate
        let gpwWired = PeripheralBattery(
            id: "logi:046D:C088:255",
            name: "G Pro Wireless Gaming Mouse",
            kind: .mouse,
            transport: .usb,
            percent: 68,
            chargingState: .charging,
            receiverKey: nil
        )
        let wiredMerged = PeripheralBatteryReader.deduplicateAndMerge(
            live: [keyboard, gpwWired],
            attachedReceiverKeys: ["logi:046D:C539", "compx:3554:FA09"],
            cache: &cache
        )
        XCTAssertEqual(wiredMerged.map(\.id), ["compx:3554:FA09", "logi:046D:C088:255"])

        // Unplugging the Logitech receiver drops the cached wireless slot cleanly
        let unplugged = PeripheralBatteryReader.deduplicateAndMerge(
            live: [keyboard],
            attachedReceiverKeys: ["compx:3554:FA09"],
            cache: &cache
        )
        XCTAssertEqual(unplugged.map(\.id), ["compx:3554:FA09"])
        XCTAssertNil(cache["logi:046D:C539:1"])
    }

    func testCompxMouse17ByteProtocol() {
        let query = CompxMouseParser.batteryQueryPacket()
        XCTAssertEqual(query.count, 17)
        XCTAssertEqual(query[0], 0x08)
        XCTAssertEqual(query[1], 0x04)
        XCTAssertEqual(query[16], 0x49)

        // Connected, 80%, discharging, 3905 mV (0x0F41)
        var reply = [UInt8](repeating: 0, count: 17)
        reply[0] = 0x08
        reply[1] = 0x04
        reply[5] = 0x02
        reply[6] = 80
        reply[7] = 0x00
        reply[8] = 0x0F
        reply[9] = 0x41
        reply[16] = (0x55 as UInt8) &- reply[0..<16].reduce(0, &+)

        let parsed = CompxMouseParser.parseBatteryReply(reply)
        XCTAssertEqual(parsed?.percent, 80)
        XCTAssertEqual(parsed?.charging, .discharging)
        XCTAssertEqual(parsed?.voltageMV, 3905)

        // Charging flag set
        reply[7] = 0x01
        reply[16] = (0x55 as UInt8) &- reply[0..<16].reduce(0, &+)
        XCTAssertEqual(CompxMouseParser.parseBatteryReply(reply)?.charging, .charging)

        // Asleep / disconnected (bytes 5 and 6 == 0)
        var asleep = [UInt8](repeating: 0, count: 17)
        asleep[0] = 0x08
        asleep[1] = 0x04
        asleep[16] = (0x55 as UInt8) &- asleep[0..<16].reduce(0, &+)
        XCTAssertNil(CompxMouseParser.parseBatteryReply(asleep))

        // Bad checksum rejected
        reply[16] ^= 0xFF
        XCTAssertNil(CompxMouseParser.parseBatteryReply(reply))
    }

    func testRazer90ByteProtocol() {
        let req = RazerParser.makeReadReport(transactionID: 0x1F, commandClass: 0x07, commandID: 0x80)
        XCTAssertEqual(req.count, 90)
        XCTAssertEqual(req[1], 0x1F)
        XCTAssertEqual(req[5], 0x02)
        XCTAssertEqual(req[6], 0x07)
        XCTAssertEqual(req[7], 0x80)
        XCTAssertEqual(req[88], 0x02 ^ 0x07 ^ 0x80)

        func makeReply(cmdID: UInt8, status: UInt8 = 0x02, arg1: UInt8) -> [UInt8] {
            var r = [UInt8](repeating: 0, count: 90)
            r[0] = status
            r[1] = 0x1F
            r[5] = 0x02
            r[6] = 0x07
            r[7] = cmdID
            r[9] = arg1
            r[88] = RazerParser.computeCRC(r)
            return r
        }

        XCTAssertEqual(RazerParser.parseBatteryLevelReply(makeReply(cmdID: 0x80, arg1: 0xFF)), 100)
        XCTAssertEqual(RazerParser.parseBatteryLevelReply(makeReply(cmdID: 0x80, arg1: 0x80)), 50)
        XCTAssertNil(RazerParser.parseBatteryLevelReply(makeReply(cmdID: 0x80, arg1: 0x00)))
        XCTAssertNil(RazerParser.parseBatteryLevelReply(makeReply(cmdID: 0x80, status: 0x03, arg1: 0x80)))

        var badCRC = makeReply(cmdID: 0x80, arg1: 0x80)
        badCRC[88] ^= 0x01
        XCTAssertNil(RazerParser.parseBatteryLevelReply(badCRC))

        XCTAssertEqual(RazerParser.parseChargingStatusReply(makeReply(cmdID: 0x84, arg1: 0x01), percent: 75), .charging)
        XCTAssertEqual(RazerParser.parseChargingStatusReply(makeReply(cmdID: 0x84, arg1: 0x01), percent: 100), .full)
        XCTAssertEqual(RazerParser.parseChargingStatusReply(makeReply(cmdID: 0x84, arg1: 0x00), percent: 75), .discharging)
    }

    func testSteelSeriesProtocol() {
        let p64 = SteelSeriesParser.batteryQueryPacket(command: 0x92, reportLength: 64)
        XCTAssertEqual(p64.count, 64)
        XCTAssertEqual(p64[0], 0x92)

        let p65 = SteelSeriesParser.batteryQueryPacket(command: 0xD2, reportLength: 65)
        XCTAssertEqual(p65.count, 65)
        XCTAssertEqual(p65[0], 0x00)
        XCTAssertEqual(p65[1], 0xD2)

        // 0x15 = 21 -> (21 - 1) * 5 = 100%, discharging
        let fullDischarging = SteelSeriesParser.parseBatteryReply([0x92, 0x15], expectedCommand: 0x92)
        XCTAssertEqual(fullDischarging?.percent, 100)
        XCTAssertEqual(fullDischarging?.charging, .discharging)

        // 0x95 = 0x80 | 21 -> 100%, full
        let fullCharging = SteelSeriesParser.parseBatteryReply([0x92, 0x95], expectedCommand: 0x92)
        XCTAssertEqual(fullCharging?.percent, 100)
        XCTAssertEqual(fullCharging?.charging, .full)

        // 0x8B = 0x80 | 11 -> 50%, charging (with leading Report ID 0x00)
        let halfCharging = SteelSeriesParser.parseBatteryReply([0x00, 0x92, 0x8B], expectedCommand: 0x92)
        XCTAssertEqual(halfCharging?.percent, 50)
        XCTAssertEqual(halfCharging?.charging, .charging)

        // Direct percentage (> 21)
        let direct = SteelSeriesParser.parseBatteryReply([0xD2, 75], expectedCommand: 0xD2)
        XCTAssertEqual(direct?.percent, 75)
        XCTAssertEqual(direct?.charging, .discharging)

        // Disconnected / zero
        XCTAssertNil(SteelSeriesParser.parseBatteryReply([0x92, 0x00], expectedCommand: 0x92))
    }

    func testReportDescriptorReportIDDetection() {
        // Real LEOBOG Hi98 Pro 0xFF02 prefix: UsagePage 0xFF02, Usage 0x02, Collection App, ReportID 0x13
        let leobogDesc = Data([0x06, 0x02, 0xFF, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x13, 0x15, 0x00])
        XCTAssertTrue(HIDSupport.reportDescriptorContainsReportID(leobogDesc, reportID: 0x13))
        XCTAssertFalse(HIDSupport.reportDescriptorContainsReportID(leobogDesc, reportID: 0x08))

        // Mouse 0x08 descriptor
        let mouseDesc = Data([0x06, 0x02, 0xFF, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x08, 0x95, 0x10])
        XCTAssertTrue(HIDSupport.reportDescriptorContainsReportID(mouseDesc, reportID: 0x08))
        XCTAssertFalse(HIDSupport.reportDescriptorContainsReportID(mouseDesc, reportID: 0x13))
    }

    func testIOPSAccessoryPowerSourceParsing() {
        // Real BLE keyboard capture (BT5.0 KB, VID 0x25A7, PID 0xFA14)
        let bleKeyboard: [String: Any] = [
            "Type": "Accessory Source",
            "Name": "BT5.0 KB",
            "Accessory Category": "Keyboard",
            "Accessory Identifier": "931EC428-00DC-8043-4413-9D8D91EB5AFC",
            "Current Capacity": 85,
            "Max Capacity": 100,
            "Power Source State": "Battery Power",
            "Transport Type": "Bluetooth LE",
            "Vendor ID": 9639,
            "Product ID": 64020,
        ]
        let parsed = PeripheralBatteryReader.parseAccessoryPowerSource(bleKeyboard)
        XCTAssertEqual(parsed?.device.id, "iops:931ec428-00dc-8043-4413-9d8d91eb5afc")
        XCTAssertEqual(parsed?.device.name, "BT5.0 KB")
        XCTAssertEqual(parsed?.device.kind, .keyboard)
        XCTAssertEqual(parsed?.device.transport, .bluetooth)
        XCTAssertEqual(parsed?.device.percent, 85)
        XCTAssertEqual(parsed?.device.chargingState, .discharging)
        XCTAssertTrue(parsed?.crossSourceKeys.contains("id:931ec428-00dc-8043-4413-9d8d91eb5afc") ?? false)

        // Internal laptop battery must be ignored
        let internalBattery: [String: Any] = [
            "Type": "InternalBattery",
            "Name": "InternalBattery-0",
            "Current Capacity": 90,
            "Max Capacity": 100,
        ]
        XCTAssertNil(PeripheralBatteryReader.parseAccessoryPowerSource(internalBattery))

        // Multi-part AirPods entry preserves Part Identifier in id and display name
        let airpodsLeft: [String: Any] = [
            "Type": "Accessory Source",
            "Name": "AirPods Pro",
            "Part Identifier": "Left",
            "Accessory Category": "Headphone",
            "Accessory Identifier": "AA-BB-CC",
            "Current Capacity": 100,
            "Max Capacity": 100,
            "Is Charging": true,
            "Transport Type": "Bluetooth",
        ]
        let parsedAirpods = PeripheralBatteryReader.parseAccessoryPowerSource(airpodsLeft)
        XCTAssertEqual(parsedAirpods?.device.id, "iops:aa-bb-cc:left")
        XCTAssertEqual(parsedAirpods?.device.name, "AirPods Pro (Left)")
        XCTAssertEqual(parsedAirpods?.device.kind, .headphones)
        XCTAssertEqual(parsedAirpods?.device.chargingState, .full)
    }
}
