import Testing
@testable import WalkingPadCore

struct WalkingPadManualSpeedTests {
    @Test func stoppedButtonsAdjustTheSavedNextStartSpeedWithinTheDeviceLimit() {
        #expect(WalkingPadSpeedTargetState.adjustedStartTargetTenths(49, by: 1, maximumTenths: 50) == 50)
        #expect(WalkingPadSpeedTargetState.adjustedStartTargetTenths(49, by: -1, maximumTenths: 50) == 48)
        #expect(WalkingPadSpeedTargetState.adjustedStartTargetTenths(50, by: 1, maximumTenths: 50) == nil)
    }

    @Test func physicalRemoteOverrideMakesNextMinusUseTheActualSpeed() {
        var target = WalkingPadSpeedTargetState()
        target.setPendingTarget(tenths: 41, now: 10)

        let changed = target.reconcile(actualSpeed: 2, isManual: true, remoteOverride: true, now: 11)
        #expect(changed)
        #expect(target.pendingTarget == nil)
        #expect(target.proposedTargetTenths(actualSpeed: 2, steps: -1, now: 11) == 19)
    }

    @Test func anUnconfirmedTargetExpiresEvenBeforeAnotherStatusPacketArrives() {
        var target = WalkingPadSpeedTargetState()
        target.setPendingTarget(tenths: 41, now: 20)
        #expect(target.proposedTargetTenths(actualSpeed: 4, steps: 1, now: 20.2) == 42)

        // Intermediate status packets do not extend the local click window.
        let early = target.reconcile(actualSpeed: 4, isManual: true, now: 22)
        #expect(!early)
        #expect(target.proposedTargetTenths(actualSpeed: 4, steps: -1, now: 22.5) == 39)
        let expired = target.reconcile(actualSpeed: 4, isManual: true, now: 23)
        #expect(expired)
        #expect(target.pendingTarget == nil)
    }

    @Test func aReportedSlowdownOverridesAnIncreaseWithoutARemoteFlag() {
        var target = WalkingPadSpeedTargetState()
        target.setPendingTarget(tenths: 41, actualSpeed: 4, now: 10)
        #expect(target.proposedTargetTenths(actualSpeed: 2, steps: -1, now: 10.1) == 19)
        let changed = target.reconcile(actualSpeed: 2, isManual: true, now: 10.1)
        #expect(changed)
        #expect(target.pendingTarget == nil)
    }

    @Test func aDropPastTheRequestedSpeedUsesTheNewMeasurement() {
        var target = WalkingPadSpeedTargetState()
        target.setPendingTarget(tenths: 35, actualSpeed: 4, now: 10)
        let converging = target.reconcile(actualSpeed: 3.8, isManual: true, now: 10.2)
        #expect(!converging)
        let crossed = target.reconcile(actualSpeed: 3.3, isManual: true, now: 10.4)
        #expect(crossed)
        #expect(target.proposedTargetTenths(actualSpeed: 3.3, steps: 1, now: 10.5) == 34)
    }

    @Test func aNewTapGetsItsOwnShortWindow() {
        var target = WalkingPadSpeedTargetState()
        target.setPendingTarget(tenths: 41, now: 30)
        target.setPendingTarget(tenths: 42, now: 30.5)
        #expect(target.proposedTargetTenths(actualSpeed: 4, steps: 1, now: 32.6) == 43)
        #expect(target.proposedTargetTenths(actualSpeed: 4, steps: 1, now: 33) == 41)
    }

    @Test func aLowerDeviceLimitAlsoClampsAnExistingSliderDraft() {
        var control = WalkingPadSpeedControlState(initialValue: 5)
        control.beginEditing()
        control.setDraft(6)
        control.setMaximumTenths(45)
        #expect(control.isEditing)
        #expect(control.submit() == 4.5)

        control.synchronize(actualSpeed: 5.2)
        #expect(control.value == 4.5)
        control.setDraft(6)
        #expect(control.submit() == 4.5)
        control.setMaximumTenths(60)
        control.setDraft(5.2)
        #expect(control.submit() == 5.2)
    }
}
