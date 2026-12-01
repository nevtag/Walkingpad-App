import Foundation

/// Keeps a locally requested speed stable while the WalkingPad's slower status
/// stream catches up. Values are represented as tenths of a kilometre per hour.
public struct WalkingPadSpeedTargetState: Equatable, Sendable {
    public private(set) var pendingTargetTenths: Int?
    // Two normal one-second polls, plus transport jitter, are enough to group
    // rapid clicks. A target that was never reached must not become the base
    // for a later adjustment.
    private static let pendingLifetime: TimeInterval = 2.5
    private var requestedAt: TimeInterval?
    private var lastMeasuredTenths: Int?

    public var pendingTarget: Double? {
        pendingTargetTenths.map { Double($0) / 10 }
    }

    public init() {}

    public func proposedTargetTenths(
        actualSpeed: Double,
        steps: Int,
        maximumTenths: Int = WalkingPadSpeedControlState.maximumTenths,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Int? {
        let actualTenths = Int((actualSpeed * 10).rounded())
        let currentPending = isFresh(at: now)
            && !contradictsTarget(measured: actualTenths)
            ? pendingTargetTenths : nil
        return Self.adjustedTenths(currentPending ?? actualTenths, by: steps, maximumTenths: maximumTenths)
    }

    /// Adjusts the saved target for the next start, in tenths of a km/h.
    /// While stopped, the measured speed and pending BLE targets are irrelevant.
    /// Returns nil for no change, including a tap beyond the profile limit.
    public static func adjustedStartTargetTenths(
        _ savedTenths: Int, by steps: Int, maximumTenths: Int
    ) -> Int? {
        adjustedTenths(savedTenths, by: steps, maximumTenths: maximumTenths)
    }

    private static func adjustedTenths(_ value: Int, by steps: Int, maximumTenths: Int) -> Int? {
        let minimum = WalkingPadSpeedControlState.minimumTenths
        let maximum = min(WalkingPadSpeedControlState.maximumTenths, max(minimum, maximumTenths))
        let base = min(maximum, max(minimum, value))
        let change = min(maximum - base, max(minimum - base, steps))
        return change == 0 ? nil : base + change
    }

    /// `actualSpeed` is the latest belt measurement (km/h); `now` is monotonic
    /// uptime in seconds, shared with reconciliation and tap events.
    public mutating func setPendingTarget(
        tenths: Int,
        actualSpeed: Double? = nil,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        pendingTargetTenths = min(
            WalkingPadSpeedControlState.maximumTenths,
            max(WalkingPadSpeedControlState.minimumTenths, tenths)
        )
        requestedAt = now
        lastMeasuredTenths = actualSpeed.map { Int(($0 * 10).rounded()) }
    }

    /// A physical remote command supersedes our target even if the band is
    /// still in manual mode. Returns true if the published target must clear.
    @discardableResult
    public mutating func reconcile(
        actualSpeed: Double,
        isManual: Bool,
        remoteOverride: Bool = false,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard isManual, !remoteOverride, isFresh(at: now) else {
            return clear()
        }
        guard let target = pendingTargetTenths else { return false }
        let actualTenths = Int((actualSpeed * 10).rounded())
        if actualTenths == target || contradictsTarget(measured: actualTenths) {
            return clear()
        }
        lastMeasuredTenths = actualTenths
        return false
    }

    @discardableResult
    public mutating func clear() -> Bool {
        guard pendingTargetTenths != nil else { return false }
        pendingTargetTenths = nil
        requestedAt = nil
        lastMeasuredTenths = nil
        return true
    }

    private func isFresh(at now: TimeInterval) -> Bool {
        guard let requestedAt else { return false }
        return (0..<Self.pendingLifetime).contains(now - requestedAt)
    }

    // Not all firmware reports a remote button. While our request is pending,
    // only no motion or motion towards it agrees with that request.
    private func contradictsTarget(measured: Int) -> Bool {
        guard let lastMeasuredTenths, let target = pendingTargetTenths else { return false }
        return measured < min(lastMeasuredTenths, target) || measured > max(lastMeasuredTenths, target)
    }
}
