import Foundation

public struct WalkingPadCounterSample: Codable, Equatable, Sendable {
    public let distanceHundredths: Int
    public let elapsedSeconds: Int
    public let steps: Int

    public init(distanceHundredths: Int, elapsedSeconds: Int, steps: Int) {
        self.distanceHundredths = max(0, distanceHundredths)
        self.elapsedSeconds = max(0, elapsedSeconds)
        self.steps = max(0, steps)
    }
}

public struct WalkingPadCounterUpdate: Equatable, Sendable {
    public let addedDistanceHundredths: Int
    public let cursor: WalkingPadCounterSample
    public let pendingReset: WalkingPadCounterSample?
    public let startedNewSession: Bool
}

public enum WalkingPadDistanceAccumulator {
    public static func update(
        previous: WalkingPadCounterSample?,
        pendingReset: WalkingPadCounterSample? = nil,
        current: WalkingPadCounterSample
    ) -> WalkingPadCounterUpdate {
        guard let previous else {
            return WalkingPadCounterUpdate(
                addedDistanceHundredths: current.distanceHundredths,
                cursor: current,
                pendingReset: nil,
                startedNewSession: true
            )
        }

        let distanceIsMonotonic = current.distanceHundredths >= previous.distanceHundredths
        let elapsedTimeIsMonotonic = current.elapsedSeconds >= previous.elapsedSeconds

        if distanceIsMonotonic, elapsedTimeIsMonotonic {
            return WalkingPadCounterUpdate(
                addedDistanceHundredths: current.distanceHundredths - previous.distanceHundredths,
                cursor: current,
                pendingReset: nil,
                startedNewSession: false
            )
        }

        if
            let pendingReset,
            current.distanceHundredths >= pendingReset.distanceHundredths,
            current.elapsedSeconds >= pendingReset.elapsedSeconds,
            current.distanceHundredths < previous.distanceHundredths,
            current.elapsedSeconds < previous.elapsedSeconds
        {
            return WalkingPadCounterUpdate(
                addedDistanceHundredths: current.distanceHundredths,
                cursor: current,
                pendingReset: nil,
                startedNewSession: true
            )
        }

        if
            current.distanceHundredths < previous.distanceHundredths,
            current.elapsedSeconds < previous.elapsedSeconds
        {
            // Erst ein folgendes, dazu monotones Paket bestätigt den Sitzungsreset.
            return WalkingPadCounterUpdate(
                addedDistanceHundredths: 0,
                cursor: previous,
                pendingReset: current,
                startedNewSession: false
            )
        }

        // Ein einzelner rückläufiger Zähler ist wahrscheinlich ein verspätetes oder
        // inkonsistentes Paket. Es wird nicht addiert und ersetzt den Cursor nicht.
        return WalkingPadCounterUpdate(
            addedDistanceHundredths: 0,
            cursor: previous,
            pendingReset: nil,
            startedNewSession: false
        )
    }
}
