import Testing
@testable import WalkingPadCore

struct WalkingPadLinkPolicyTests {
    @Test func aStoppedFrameExpiresWithoutNeedingAnotherFrame() throws {
        let stopped = try status(state: 0, speedTenths: 0)
        #expect(!WalkingPadLinkPolicy.isDefinitelyStopped(nil, lastStatusUptime: nil, now: 10))
        #expect(WalkingPadLinkPolicy.isDefinitelyStopped(stopped, lastStatusUptime: 10, now: 12.49))
        #expect(!WalkingPadLinkPolicy.isDefinitelyStopped(stopped, lastStatusUptime: 10, now: 12.5))
        // A fresh frame, not the mere continued existence of a BLE link, restores permission.
        #expect(WalkingPadLinkPolicy.isDefinitelyStopped(stopped, lastStatusUptime: 13, now: 13))
    }

    @Test func standstillRequiresConsistentFreshMotionAndSpeed() throws {
        let standby = try status(state: 5, speedTenths: 0)
        let transitioning = try status(state: 1, speedTenths: 0)
        let moving = try status(state: 0, speedTenths: 20)
        #expect(WalkingPadLinkPolicy.isDefinitelyStopped(standby, lastStatusUptime: 10, now: 11))
        #expect(!WalkingPadLinkPolicy.isDefinitelyStopped(transitioning, lastStatusUptime: 10, now: 11))
        #expect(!WalkingPadLinkPolicy.isDefinitelyStopped(moving, lastStatusUptime: 10, now: 11))
        #expect(!WalkingPadLinkPolicy.isDefinitelyStopped(standby, lastStatusUptime: nil, now: 11))
    }

    @Test func searchingOrSelectingNeverReplacesTheActivePeripheral() {
        #expect(!WalkingPadLinkPolicy.canSelectDevice(poweredOn: false, hasActivePeripheral: false))
        #expect(WalkingPadLinkPolicy.canSelectDevice(poweredOn: true, hasActivePeripheral: false))
        #expect(!WalkingPadLinkPolicy.canSelectDevice(poweredOn: true, hasActivePeripheral: true))
    }

    private func status(state: UInt8, speedTenths: UInt8) throws -> WalkingPadStatus {
        let payload = [0xF8, 0xA2, state, speedTenths, WalkingPadMode.manual.rawValue]
            + [UInt8](repeating: 0, count: 13)
        return try WalkingPadStatus.parse(WalkingPadPacket.frame(payload))
    }
}
