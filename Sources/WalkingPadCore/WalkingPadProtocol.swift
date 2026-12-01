import Foundation

public enum WalkingPadMode: UInt8, CaseIterable, Identifiable, Sendable {
    case automatic = 0
    case manual = 1
    case standby = 2

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .automatic: L10n.text("Automatisch")
        case .manual: L10n.text("Manuell")
        case .standby: L10n.text("Standby")
        }
    }
}

public struct WalkingPadStatus: Equatable, Sendable {
    public let beltState: UInt8
    public let speedKilometersPerHour: Double
    public let mode: WalkingPadMode?
    public let elapsedSeconds: Int
    public let distanceKilometers: Double
    public let steps: Int
    public let requestedSpeed: Double
    public let remoteButton: UInt8
    public let rawData: Data

    public var isRunning: Bool {
        speedKilometersPerHour > 0
    }

    public static func parse(_ data: Data) throws -> WalkingPadStatus {
        let bytes = [UInt8](data)

        guard bytes.count >= 20 else {
            throw WalkingPadProtocolError.packetTooShort(actual: bytes.count)
        }
        guard bytes[0] == 0xF8, bytes[1] == 0xA2 else {
            throw WalkingPadProtocolError.unsupportedPacket
        }
        guard bytes.last == 0xFD else {
            throw WalkingPadProtocolError.invalidTerminator
        }

        let expectedChecksum = WalkingPadPacket.checksum(for: bytes)
        guard bytes[bytes.count - 2] == expectedChecksum else {
            throw WalkingPadProtocolError.invalidChecksum(
                expected: expectedChecksum,
                actual: bytes[bytes.count - 2]
            )
        }

        return WalkingPadStatus(
            beltState: bytes[2],
            speedKilometersPerHour: Double(bytes[3]) / 10,
            mode: WalkingPadMode(rawValue: bytes[4]),
            elapsedSeconds: WalkingPadPacket.readUInt24(bytes, at: 5),
            distanceKilometers: Double(WalkingPadPacket.readUInt24(bytes, at: 8)) / 100,
            steps: WalkingPadPacket.readUInt24(bytes, at: 11),
            requestedSpeed: bytes[14] == 0 ? 0 : Double(bytes[14]) / 30,
            remoteButton: bytes[16],
            rawData: data
        )
    }
}

public struct WalkingPadProfile: Equatable, Sendable {
    public let goalType: UInt8
    public let goalValue: Int
    public let calibrationState: UInt8
    public let maximumSpeedTenths: Int
    public let startSpeedKilometersPerHour: Double
    public let automaticStart: Bool
    public let sensitivity: UInt8
    public let displayMask: UInt8
    public let childLock: Bool
    public let usesMiles: Bool
    public let rawData: Data

    public var maximumSpeedKilometersPerHour: Double {
        Double(maximumSpeedTenths) / 10
    }

    public static func parse(_ data: Data) throws -> WalkingPadProfile {
        let bytes = [UInt8](data)

        guard bytes.count >= 16 else {
            throw WalkingPadProtocolError.packetTooShort(actual: bytes.count)
        }
        guard bytes[0] == 0xF8, bytes[1] == 0xA6 else {
            throw WalkingPadProtocolError.unsupportedPacket
        }
        guard bytes.last == 0xFD else {
            throw WalkingPadProtocolError.invalidTerminator
        }

        let expectedChecksum = WalkingPadPacket.checksum(for: bytes)
        guard bytes[bytes.count - 2] == expectedChecksum else {
            throw WalkingPadProtocolError.invalidChecksum(
                expected: expectedChecksum,
                actual: bytes[bytes.count - 2]
            )
        }

        return WalkingPadProfile(
            goalType: bytes[2],
            goalValue: WalkingPadPacket.readUInt24(bytes, at: 3),
            calibrationState: bytes[6],
            maximumSpeedTenths: Int(bytes[7]),
            startSpeedKilometersPerHour: Double(bytes[8]) / 10,
            automaticStart: bytes[9] != 0,
            sensitivity: bytes[10],
            displayMask: bytes[11],
            childLock: bytes[12] != 0,
            usesMiles: bytes[13] != 0,
            rawData: data
        )
    }
}

public enum WalkingPadCommand {
    public static let status = WalkingPadPacket.frame([0xF7, 0xA2, 0x00, 0x00])
    public static let profile = WalkingPadPacket.frame([0xF7, 0xA6, 0x00, 0x00, 0x00, 0x00, 0x00])
    public static let start = WalkingPadPacket.frame([0xF7, 0xA2, 0x04, 0x01])
    public static let stop = WalkingPadPacket.frame([0xF7, 0xA2, 0x01, 0x00])

    public static func setMode(_ mode: WalkingPadMode) -> Data {
        WalkingPadPacket.frame([0xF7, 0xA2, 0x02, mode.rawValue])
    }

    public static func setSpeed(kilometersPerHour speed: Double) throws -> Data {
        guard (0.5...6.0).contains(speed) else {
            throw WalkingPadProtocolError.speedOutOfRange(speed)
        }

        let tenths = UInt8((speed * 10).rounded())
        return WalkingPadPacket.frame([0xF7, 0xA2, 0x01, tenths])
    }

    public static func setMaximumSpeed(kilometersPerHour speed: Double) throws -> Data {
        guard speed.isFinite, (0.5...6.0).contains(speed) else {
            throw WalkingPadProtocolError.speedOutOfRange(speed)
        }

        let scaled = speed * 10
        let rounded = scaled.rounded()
        guard abs(scaled - rounded) < 0.000_001 else {
            throw WalkingPadProtocolError.invalidSpeedIncrement(speed)
        }

        let tenths = UInt8(rounded)
        return WalkingPadPacket.frame([0xF7, 0xA6, 0x03, 0x00, 0x00, 0x00, tenths])
    }
}

public enum WalkingPadProtocolError: Error, LocalizedError, Equatable {
    case packetTooShort(actual: Int)
    case invalidPacketLength(expected: Int, actual: Int)
    case unsupportedPacket
    case invalidTerminator
    case invalidChecksum(expected: UInt8, actual: UInt8)
    case speedOutOfRange(Double)
    case invalidSpeedIncrement(Double)

    public var errorDescription: String? {
        switch self {
        case .packetTooShort(let actual):
            L10n.format("BLE-Paket ist zu kurz (%d Byte).", actual)
        case .invalidPacketLength(let expected, let actual):
            L10n.format("BLE-Paket hat %d statt %d Byte.", actual, expected)
        case .unsupportedPacket:
            L10n.text("BLE-Paket hat einen unbekannten Typ.")
        case .invalidTerminator:
            L10n.text("BLE-Paket endet nicht mit 0xFD.")
        case .invalidChecksum(let expected, let actual):
            L10n.format("Prüfsumme ungültig (erwartet %@, empfangen %@).", expected.hex, actual.hex)
        case .speedOutOfRange(let speed):
            L10n.format("%@ km/h liegt außerhalb des sicheren Bereichs von 0,5 bis 6,0 km/h.", speed.formatted())
        case .invalidSpeedIncrement(let speed):
            L10n.format("%@ km/h liegt nicht auf einem 0,1-km/h-Schritt.", speed.formatted())
        }
    }
}

public enum WalkingPadPacket {
    public static func frame(_ payload: [UInt8]) -> Data {
        var bytes = payload + [0x00, 0xFD]
        bytes[bytes.count - 2] = checksum(for: bytes)
        return Data(bytes)
    }

    public static func checksum(for bytes: [UInt8]) -> UInt8 {
        guard bytes.count >= 3 else { return 0 }
        let sum = bytes[1..<(bytes.count - 2)].reduce(0) { $0 + Int($1) }
        return UInt8(truncatingIfNeeded: sum)
    }

    public static func readUInt24(_ bytes: [UInt8], at index: Int) -> Int {
        (Int(bytes[index]) << 16) | (Int(bytes[index + 1]) << 8) | Int(bytes[index + 2])
    }
}

public extension Data {
    var walkingPadHex: String {
        map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

private extension UInt8 {
    var hex: String {
        String(format: "0x%02X", self)
    }
}
