import Foundation

public enum WalkingPadSpeedRampPlanError: Error, LocalizedError, Equatable, Sendable {
    case targetOutOfRange(targetTenths: Int, maximumTenths: Int)
    case invalidDuration(milliseconds: Int)

    public var errorDescription: String? {
        switch self {
        case .targetOutOfRange(let targetTenths, let maximumTenths):
            L10n.format(
                "Das Rampenziel %.1f km/h liegt außerhalb des Bereichs bis %.1f km/h.",
                Double(targetTenths) / 10,
                Double(maximumTenths) / 10
            )
        case .invalidDuration:
            L10n.text("Die Hochlaufzeit muss größer als null sein.")
        }
    }
}

/// A deterministic, logarithmic speed ramp expressed in protocol-native
/// tenths of a kilometre per hour.
public struct WalkingPadSpeedRampPlan: Equatable, Sendable {
    public let startTenths: Int
    public let targetTenths: Int
    public let durationMilliseconds: Int

    public init(
        targetTenths: Int,
        durationMilliseconds: Int,
        maximumTenths: Int = WalkingPadSpeedControlState.maximumTenths
    ) throws {
        let minimumTenths = WalkingPadSpeedControlState.minimumTenths
        let effectiveMaximum = min(
            maximumTenths,
            WalkingPadSpeedControlState.maximumTenths
        )

        guard targetTenths >= minimumTenths,
              targetTenths <= effectiveMaximum
        else {
            throw WalkingPadSpeedRampPlanError.targetOutOfRange(
                targetTenths: targetTenths,
                maximumTenths: effectiveMaximum
            )
        }
        guard durationMilliseconds > 0 else {
            throw WalkingPadSpeedRampPlanError.invalidDuration(
                milliseconds: durationMilliseconds
            )
        }

        self.startTenths = max(minimumTenths, (targetTenths + 1) / 2)
        self.targetTenths = targetTenths
        self.durationMilliseconds = durationMilliseconds
    }

    /// Returns the quantized target for an elapsed time. Times outside the
    /// plan are clamped to its exact start and end values.
    public func targetTenths(atElapsedMilliseconds elapsedMilliseconds: Int) -> Int {
        guard elapsedMilliseconds > 0 else { return startTenths }
        guard elapsedMilliseconds < durationMilliseconds else { return targetTenths }
        guard startTenths < targetTenths else { return targetTenths }

        let normalizedTime = Double(elapsedMilliseconds) / Double(durationMilliseconds)
        let eMinusOne = exp(1.0) - 1.0
        let progress = log1p(eMinusOne * normalizedTime)
        let continuousTarget = Double(startTenths)
            + Double(targetTenths - startTenths) * progress
        let quantizedTarget = Int(
            continuousTarget.rounded(.toNearestOrAwayFromZero)
        )

        // The configured target is a deadline, not merely the upper bound of
        // the curve. Quantization must therefore not emit it before the exact
        // end of the requested ramp duration.
        return min(targetTenths - 1, max(startTenths, quantizedTarget))
    }
}
