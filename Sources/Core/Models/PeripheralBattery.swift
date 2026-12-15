import Foundation

/// Battery and charging state for a wireless or wired external peripheral
/// (mouse, keyboard, trackpad, headphones, etc.).
public struct PeripheralBattery: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case mouse
        case keyboard
        case trackpad
        case headphones
        case gamepad
        case other
    }

    public enum ChargingState: String, Equatable, Sendable {
        case discharging
        case charging
        case full
        case unknown
    }

    public enum Transport: String, Sendable {
        case wireless24G
        case bluetooth
        case usb
    }

    public let id: String
    public var name: String
    public var isGenericName: Bool
    public var kind: Kind
    public var transport: Transport
    public var percent: Int?
    public var chargingState: ChargingState
    public var voltageMillivolts: Int?
    public var isAsleep: Bool
    public var updatedAt: Date
    /// Receiver identifier (`logi:046D:C539`, `compx:3554:FA09`, …) used to
    /// retain sleeping cached entries only while the dongle stays attached.
    public var receiverKey: String?

    public init(
        id: String,
        name: String,
        isGenericName: Bool = false,
        kind: Kind,
        transport: Transport,
        percent: Int?,
        chargingState: ChargingState = .unknown,
        voltageMillivolts: Int? = nil,
        isAsleep: Bool = false,
        updatedAt: Date = Date(),
        receiverKey: String? = nil
    ) {
        self.id = id
        self.name = name
        self.isGenericName = isGenericName
        self.kind = kind
        self.transport = transport
        self.percent = percent
        self.chargingState = chargingState
        self.voltageMillivolts = voltageMillivolts
        self.isAsleep = isAsleep
        self.updatedAt = updatedAt
        self.receiverKey = receiverKey
    }
}

public struct PeripheralBatteryScanResult: Equatable, Sendable {
    public var devices: [PeripheralBattery]
    public var needsInputMonitoring: Bool
    public var blockedDevices: [String]

    public init(
        devices: [PeripheralBattery] = [],
        needsInputMonitoring: Bool = false,
        blockedDevices: [String] = []
    ) {
        self.devices = devices
        self.needsInputMonitoring = needsInputMonitoring
        self.blockedDevices = blockedDevices
    }
}
