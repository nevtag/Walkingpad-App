import CoreBluetooth
import Foundation
import WalkingPadCore

enum AppMetadata {
    static let fallbackVersion = "0.10.2"
    static let fallbackBundleIdentifier = "org.walkingpad.sf2310"
    static let bleProtocol = "FEE7 · FE01/FE02"

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? fallbackVersion
    }

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? fallbackBundleIdentifier
    }
}

struct DiscoveredDevice: Identifiable {
    let peripheral: CBPeripheral
    var name: String
    var rssi: Int
    var isLikelyWalkingPad: Bool

    var id: UUID { peripheral.identifier }
}

enum ConnectionState: Equatable {
    case bluetoothUnavailable(String)
    case idle
    case scanning
    case connecting(String)
    case discovering(String)
    case ready(String)
    case disconnected
    case failed(String)

    var title: String {
        switch self {
        case .bluetoothUnavailable: L10n.text("Bluetooth nicht verfügbar")
        case .idle: L10n.text("Bereit zum Suchen")
        case .scanning: L10n.text("Suche läuft")
        case .connecting(let name): L10n.format("Verbinde mit %@", name)
        case .discovering(let name): L10n.format("Prüfe %@", name)
        case .ready(let name): L10n.format("Verbunden mit %@", name)
        case .disconnected: L10n.text("Verbindung getrennt")
        case .failed: L10n.text("Verbindung fehlgeschlagen")
        }
    }

    var detail: String? {
        switch self {
        case .bluetoothUnavailable(let message), .failed(let message): message
        default: nil
        }
    }

    var canDisconnect: Bool {
        switch self {
        case .connecting, .discovering, .ready:
            true
        default:
            false
        }
    }
}

enum MaximumSpeedUpdateState: Equatable {
    case idle
    case updating(targetTenths: Int)
    case succeeded(valueTenths: Int)
    case failed(String)

    var isUpdating: Bool {
        if case .updating = self { return true }
        return false
    }
}

enum ModeUpdateState: Equatable {
    case idle
    case updating(WalkingPadMode)
    case succeeded(WalkingPadMode)
    case failed(requested: WalkingPadMode, message: String)

    var isUpdating: Bool {
        if case .updating = self { return true }
        return false
    }
}

struct PacketLogEntry: Identifiable {
    enum Direction {
        case sent
        case received

        var symbol: String { self == .sent ? "↑" : "↓" }
    }

    let id = UUID()
    let timestamp = Date()
    let direction: Direction
    let label: String
    let hex: String
}
