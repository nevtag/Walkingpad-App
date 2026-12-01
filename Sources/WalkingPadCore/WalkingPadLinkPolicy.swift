import Foundation

/// Rules that depend on the BLE link or its latest valid A2 status, not on the UI.
public enum WalkingPadLinkPolicy {
    /// Seconds from receipt of an A2 frame until its motion state becomes unknown.
    public static let statusLifetime: TimeInterval = 2.5

    /// Both times are monotonic uptime in seconds, never wall-clock timestamps.
    public static func hasFreshStatus(lastStatusUptime: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastStatusUptime else { return false }
        return (0..<statusLifetime).contains(now - lastStatusUptime)
    }

    /// Zero speed alone is not proof of standstill during a belt transition.
    public static func isDefinitelyStopped(
        _ status: WalkingPadStatus?,
        lastStatusUptime: TimeInterval?,
        now: TimeInterval
    ) -> Bool {
        guard hasFreshStatus(lastStatusUptime: lastStatusUptime, now: now), let status else {
            return false
        }
        return status.speedKilometersPerHour == 0 && (status.beltState == 0 || status.beltState == 5)
    }

    /// A selected peripheral owns the link from the first connection attempt through reconnect.
    /// Neither a new scan nor a device-row click may displace it.
    public static func canSelectDevice(poweredOn: Bool, hasActivePeripheral: Bool) -> Bool {
        poweredOn && !hasActivePeripheral
    }
}
