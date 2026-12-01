import Foundation

public struct WalkingPadSpeedControlState: Equatable, Sendable {
    public static let minimumTenths = 5
    public static let maximumTenths = 60
    public static let minimumSpeed = 0.5
    public static let maximumSpeed = 6.0
    public static let speedStep = 0.1

    private var tenths: Int
    private var deviceMaximumTenths = Self.maximumTenths
    public private(set) var hasDraft = false
    public private(set) var isEditing = false

    public var value: Double {
        Double(tenths) / 10
    }

    public init(initialValue: Double = 1.0) {
        tenths = Self.normalizedTenths(initialValue, maximum: Self.maximumTenths)
    }

    /// Applies a newly received profile limit to the displayed value and any
    /// active draft without committing a speed command.
    public mutating func setMaximumTenths(_ maximumTenths: Int) {
        deviceMaximumTenths = min(Self.maximumTenths, max(Self.minimumTenths, maximumTenths))
        tenths = min(tenths, deviceMaximumTenths)
    }

    public mutating func synchronize(actualSpeed: Double?) {
        guard !hasDraft, !isEditing, let actualSpeed, actualSpeed >= 0 else {
            return
        }
        tenths = Self.normalizedTenths(actualSpeed, maximum: deviceMaximumTenths)
    }

    public mutating func reset(actualSpeed: Double?) {
        isEditing = false
        hasDraft = false
        if let actualSpeed, actualSpeed >= 0 {
            tenths = Self.normalizedTenths(actualSpeed, maximum: deviceMaximumTenths)
        }
    }

    public mutating func beginEditing() {
        isEditing = true
        hasDraft = true
    }

    public mutating func finishEditing() {
        isEditing = false
    }

    public mutating func setDraft(_ speed: Double) {
        tenths = Self.normalizedTenths(speed, maximum: deviceMaximumTenths)
        hasDraft = true
    }

    public mutating func step(by steps: Int) {
        tenths = min(deviceMaximumTenths, max(Self.minimumTenths, tenths + steps))
        hasDraft = true
    }

    @discardableResult
    public mutating func submit() -> Double {
        isEditing = false
        hasDraft = false
        return value
    }

    private static func normalizedTenths(_ speed: Double, maximum: Int) -> Int {
        let finiteSpeed = speed.isFinite ? speed : minimumSpeed
        let boundedSpeed = min(Double(maximum) / 10, max(minimumSpeed, finiteSpeed))
        return Int((boundedSpeed * 10).rounded())
    }
}
