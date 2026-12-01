import Foundation
import Testing
@testable import WalkingPadCore

struct WalkingPadProtocolTests {
    @Test func buildsKnownCommands() throws {
        #expect([UInt8](WalkingPadCommand.status) == [0xF7, 0xA2, 0x00, 0x00, 0xA2, 0xFD])
        #expect([UInt8](WalkingPadCommand.setMode(.automatic)) == [0xF7, 0xA2, 0x02, 0x00, 0xA4, 0xFD])
        #expect([UInt8](WalkingPadCommand.setMode(.manual)) == [0xF7, 0xA2, 0x02, 0x01, 0xA5, 0xFD])
        #expect([UInt8](WalkingPadCommand.setMode(.standby)) == [0xF7, 0xA2, 0x02, 0x02, 0xA6, 0xFD])
        #expect([UInt8](WalkingPadCommand.start) == [0xF7, 0xA2, 0x04, 0x01, 0xA7, 0xFD])
        #expect([UInt8](WalkingPadCommand.stop) == [0xF7, 0xA2, 0x01, 0x00, 0xA3, 0xFD])
        #expect([UInt8](try WalkingPadCommand.setSpeed(kilometersPerHour: 2.5)) == [0xF7, 0xA2, 0x01, 0x19, 0xBC, 0xFD])
        #expect([UInt8](try WalkingPadCommand.setSpeed(kilometersPerHour: 4.1)) == [0xF7, 0xA2, 0x01, 0x29, 0xCC, 0xFD])
        #expect([UInt8](try WalkingPadCommand.setSpeed(kilometersPerHour: 6.0)) == [0xF7, 0xA2, 0x01, 0x3C, 0xDF, 0xFD])
        #expect([UInt8](WalkingPadCommand.profile) == [0xF7, 0xA6, 0x00, 0x00, 0x00, 0x00, 0x00, 0xA6, 0xFD])
        #expect([UInt8](try WalkingPadCommand.setMaximumSpeed(kilometersPerHour: 0.5)) == [0xF7, 0xA6, 0x03, 0x00, 0x00, 0x00, 0x05, 0xAE, 0xFD])
        #expect([UInt8](try WalkingPadCommand.setMaximumSpeed(kilometersPerHour: 4.5)) == [0xF7, 0xA6, 0x03, 0x00, 0x00, 0x00, 0x2D, 0xD6, 0xFD])
        #expect([UInt8](try WalkingPadCommand.setMaximumSpeed(kilometersPerHour: 6.0)) == [0xF7, 0xA6, 0x03, 0x00, 0x00, 0x00, 0x3C, 0xE5, 0xFD])
    }

    @Test func rejectsUnsafeSpeed() {
        #expect(throws: WalkingPadProtocolError.speedOutOfRange(6.1)) {
            try WalkingPadCommand.setSpeed(kilometersPerHour: 6.1)
        }
        #expect(throws: WalkingPadProtocolError.invalidSpeedIncrement(4.55)) {
            try WalkingPadCommand.setMaximumSpeed(kilometersPerHour: 4.55)
        }
        #expect(throws: WalkingPadProtocolError.self) {
            try WalkingPadCommand.setMaximumSpeed(kilometersPerHour: .infinity)
        }
    }

    @Test func buildsEveryMaximumSpeedStep() throws {
        for tenths in 5...60 {
            let packet = [UInt8](try WalkingPadCommand.setMaximumSpeed(
                kilometersPerHour: Double(tenths) / 10
            ))

            #expect(Array(packet[0...5]) == [0xF7, 0xA6, 0x03, 0x00, 0x00, 0x00])
            #expect(packet[6] == UInt8(tenths))
            #expect(packet[7] == WalkingPadPacket.checksum(for: packet))
            #expect(packet[8] == 0xFD)
        }
    }

    @Test func parsesCurrentStatusPacket() throws {
        let packet = makeStatusPacket(
            state: 1,
            speedTenths: 35,
            mode: 1,
            elapsedSeconds: 123,
            distanceHundredths: 42,
            steps: 1_000,
            remoteButton: 2
        )

        let status = try WalkingPadStatus.parse(packet)

        #expect(status.beltState == 1)
        #expect(status.speedKilometersPerHour == 3.5)
        #expect(status.mode == .manual)
        #expect(status.elapsedSeconds == 123)
        #expect(status.distanceKilometers == 0.42)
        #expect(status.steps == 1_000)
        #expect(status.remoteButton == 2)
        #expect(status.isRunning)
    }

    @Test func parsesAutomaticStatusWhereAppTargetDoesNotControlActualSpeed() throws {
        let packet = Data([
            0xF8, 0xA2, 0x01, 0x3C, 0x00,
            0x00, 0x00, 0x5E,
            0x00, 0x00, 0x0E,
            0x00, 0x00, 0x9E,
            0x7B, 0x00, 0x00, 0x00,
            0x64, 0xFD
        ])

        let status = try WalkingPadStatus.parse(packet)

        #expect(status.beltState == 1)
        #expect(status.mode == .automatic)
        #expect(status.speedKilometersPerHour == 6.0)
        #expect(abs(status.requestedSpeed - 4.1) < 0.000_001)
        #expect(status.elapsedSeconds == 94)
        #expect(status.distanceKilometers == 0.14)
        #expect(status.steps == 158)
    }

    @Test func frameAssemblerReassemblesTheReportedThreePlusSeventeenByteStatusResponse() {
        let packet = reportedFragmentedStatusPacket
        var assembler = WalkingPadFrameAssembler()

        let firstFrames = assembler.append(Data(packet.prefix(3)))
        #expect(firstFrames.isEmpty)
        #expect(assembler.bufferedByteCount == 3)

        let secondFrames = assembler.append(Data(packet.dropFirst(3)))
        #expect(secondFrames == [packet])
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func frameAssemblerReturnsACompleteFrameImmediately() {
        let packet = reportedFragmentedStatusPacket
        var assembler = WalkingPadFrameAssembler()

        #expect(assembler.append(packet) == [packet])
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func frameAssemblerReturnsMultipleKnownFramesFromOneChunk() {
        let status = reportedFragmentedStatusPacket
        var profileBytes: [UInt8] = [
            0xF8, 0xA6, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x3C,
            0x1E, 0x00, 0x02, 0x07, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x13, 0xFD
        ]
        profileBytes[18] = WalkingPadPacket.checksum(for: profileBytes)
        let profile = Data(profileBytes)
        var assembler = WalkingPadFrameAssembler()

        #expect(assembler.append(status + profile) == [status, profile])
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func frameAssemblerAcceptsBothDeviceProfileLengths() throws {
        var shortBytes: [UInt8] = [
            0xF8, 0xA6, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x3C,
            0x1E, 0x00, 0x02, 0x07, 0x00, 0x00, 0x00, 0xFD
        ]
        shortBytes[14] = WalkingPadPacket.checksum(for: shortBytes)
        let shortProfile = Data(shortBytes)
        let reportedProfile = Data([
            0xF8, 0xA6, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x3C,
            0x1E, 0x00, 0x02, 0x07, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x13, 0xFD
        ])
        var assembler = WalkingPadFrameAssembler()

        #expect(assembler.append(shortProfile) == [shortProfile])
        #expect(assembler.append(Data(reportedProfile.prefix(7))).isEmpty)
        #expect(assembler.bufferedByteCount == 7)
        #expect(assembler.append(Data(reportedProfile.dropFirst(7))) == [reportedProfile])
        #expect(assembler.bufferedByteCount == 0)

        let shortParsed = try WalkingPadProfile.parse(shortProfile)
        let reportedParsed = try WalkingPadProfile.parse(reportedProfile)
        #expect(shortParsed.maximumSpeedKilometersPerHour == 6.0)
        #expect(reportedParsed.maximumSpeedKilometersPerHour == 6.0)
        #expect(reportedParsed.startSpeedKilometersPerHour == 3.0)
        #expect(reportedParsed.sensitivity == 2)
    }

    @Test func frameAssemblerDoesNotShortenTwentyByteProfileAtInnerTerminator() {
        var bytes: [UInt8] = [
            0xF8, 0xA6, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x3C,
            0x1E, 0x00, 0x02, 0x07, 0x00, 0x00, 0x00, 0xFD,
            0x00, 0x00, 0x00, 0xFD
        ]
        bytes[18] = WalkingPadPacket.checksum(for: bytes)
        let profile = Data(bytes)
        var assembler = WalkingPadFrameAssembler()

        #expect(assembler.append(Data(profile.prefix(16))).isEmpty)
        #expect(assembler.bufferedByteCount == 16)
        #expect(assembler.append(Data(profile.dropFirst(16))) == [profile])
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func frameAssemblerReassemblesTwentyByteProfileAtEverySplit() {
        let profile = Data([
            0xF8, 0xA6, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x3C,
            0x1E, 0x00, 0x02, 0x07, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x13, 0xFD
        ])

        for split in 1..<profile.count {
            var assembler = WalkingPadFrameAssembler()
            #expect(assembler.append(Data(profile.prefix(split))).isEmpty)
            #expect(assembler.append(Data(profile.dropFirst(split))) == [profile])
            #expect(assembler.bufferedByteCount == 0)
        }
    }

    @Test func frameAssemblerResynchronizesAfterInvalidTwentyByteProfile() {
        var invalidProfile: [UInt8] = [
            0xF8, 0xA6, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x3C,
            0x1E, 0x00, 0x02, 0x07, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x13, 0xFD
        ]
        invalidProfile[18] ^= 0xFF
        var assembler = WalkingPadFrameAssembler()

        #expect(
            assembler.append(Data(invalidProfile) + reportedFragmentedStatusPacket)
                == [reportedFragmentedStatusPacket]
        )
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func frameAssemblerResynchronizesFromFalseStatusHeaderToShortProfile() {
        var profileBytes: [UInt8] = [
            0xF8, 0xA6, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x3C,
            0x1E, 0x00, 0x02, 0x07, 0x00, 0x00, 0x00, 0xFD
        ]
        profileBytes[14] = WalkingPadPacket.checksum(for: profileBytes)
        let profile = Data(profileBytes)
        let falseStatusPrefix = Data([0xF8, 0xA2, 0x55, 0x55])
        var assembler = WalkingPadFrameAssembler()

        #expect(assembler.append(falseStatusPrefix + profile) == [profile])
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func frameAssemblerDiscardsNoiseAndResynchronizesAtTheNextValidHeader() {
        let packet = reportedFragmentedStatusPacket
        var assembler = WalkingPadFrameAssembler()

        #expect(assembler.append(Data(repeating: 0x55, count: 4_096)).isEmpty)
        #expect(assembler.bufferedByteCount == 0)

        // The first known header is false and has no terminator at its expected
        // length. The assembler must recover the real header nested after it.
        let malformedPrefix = Data([0x99, 0xF8, 0x42, 0xF8, 0xA2, 0x00])
        #expect(assembler.append(malformedPrefix + packet) == [packet])
        #expect(assembler.bufferedByteCount == 0)

        // Only a possible split header byte may survive otherwise-useless noise.
        #expect(assembler.append(Data([0x10, 0x20, 0xF8])).isEmpty)
        #expect(assembler.bufferedByteCount == 1)
        #expect(assembler.append(Data([0x01, 0x02])).isEmpty)
        #expect(assembler.bufferedByteCount == 0)
    }

    @Test func frameAssemblerDoesNotTreatAnInnerFDByteAsTheFrameEnd() {
        var bytes = [UInt8](reportedFragmentedStatusPacket)
        bytes[5] = 0xFD
        bytes[18] = WalkingPadPacket.checksum(for: bytes)
        let packet = Data(bytes)
        var assembler = WalkingPadFrameAssembler()

        #expect(assembler.append(Data(packet.prefix(6))).isEmpty)
        #expect(assembler.append(Data(packet.dropFirst(6))) == [packet])
    }

    @Test func frameAssemblerResetDiscardsAnIncompleteFrame() {
        let packet = reportedFragmentedStatusPacket
        var assembler = WalkingPadFrameAssembler()

        #expect(assembler.append(Data(packet.prefix(3))).isEmpty)
        #expect(assembler.bufferedByteCount == 3)

        assembler.reset()
        #expect(assembler.bufferedByteCount == 0)
        #expect(assembler.append(Data(packet.dropFirst(3))).isEmpty)
        #expect(assembler.bufferedByteCount == 0)
        #expect(assembler.append(packet) == [packet])
    }

    @Test func speedControlTracksActualSpeedUntilTheUserCreatesADraft() {
        var control = WalkingPadSpeedControlState(initialValue: 1.0)

        control.synchronize(actualSpeed: 3.4)
        #expect(control.value == 3.4)

        control.beginEditing()
        control.setDraft(4.2)
        control.finishEditing()
        control.synchronize(actualSpeed: 3.5)

        #expect(control.value == 4.2)
        #expect(control.hasDraft)
        #expect(!control.isEditing)

        #expect(control.submit() == 4.2)
        control.synchronize(actualSpeed: 3.6)
        #expect(control.value == 3.6)
    }

    @Test func speedControlAdjustsInTenthsAndUsesMinimumTargetWhenStopped() {
        var control = WalkingPadSpeedControlState(initialValue: 2.0)

        control.synchronize(actualSpeed: 0)
        #expect(control.value == WalkingPadSpeedControlState.minimumSpeed)

        control.step(by: 1)
        #expect(control.submit() == 0.6)

        control.setDraft(9.0)
        #expect(control.submit() == WalkingPadSpeedControlState.maximumSpeed)
    }

    @Test func speedControlResetDiscardsAnObsoleteDraft() {
        var control = WalkingPadSpeedControlState(initialValue: 2.0)
        control.setDraft(4.0)

        control.reset(actualSpeed: 3.1)

        #expect(control.value == 3.1)
        #expect(!control.hasDraft)
        #expect(!control.isEditing)
    }

    @Test func rapidSpeedStepsAccumulateWhileStatusIsStillStale() {
        var target = WalkingPadSpeedTargetState()

        let first = target.proposedTargetTenths(actualSpeed: 3.4, steps: 1)
        #expect(first == 35)
        target.setPendingTarget(tenths: first!)

        let second = target.proposedTargetTenths(actualSpeed: 3.4, steps: 1)
        #expect(second == 36)
        target.setPendingTarget(tenths: second!)

        let third = target.proposedTargetTenths(actualSpeed: 3.4, steps: 1)
        #expect(third == 37)
        target.setPendingTarget(tenths: third!)

        let staleStatusClearedTarget = target.reconcile(actualSpeed: 3.5, isManual: true)
        #expect(!staleStatusClearedTarget)
        #expect(target.pendingTarget == 3.7)
        let matchingStatusClearedTarget = target.reconcile(actualSpeed: 3.7, isManual: true)
        #expect(matchingStatusClearedTarget)
        #expect(target.pendingTarget == nil)
    }

    @Test func speedTargetHonorsDeviceMaximumAndClearsOutsideManualMode() {
        var target = WalkingPadSpeedTargetState()

        #expect(target.proposedTargetTenths(actualSpeed: 4.5, steps: 1, maximumTenths: 45) == nil)
        #expect(target.proposedTargetTenths(actualSpeed: 0, steps: -1, maximumTenths: 45) == nil)

        target.setPendingTarget(tenths: 60)
        #expect(target.proposedTargetTenths(actualSpeed: 4.5, steps: -1, maximumTenths: 45) == 44)

        target.setPendingTarget(tenths: 40)
        let leavingManualClearedTarget = target.reconcile(actualSpeed: 3.5, isManual: false)
        #expect(leavingManualClearedTarget)
        #expect(target.pendingTarget == nil)
    }

    @Test func rejectsInvalidChecksum() {
        var bytes = [UInt8](makeStatusPacket(
            state: 1,
            speedTenths: 10,
            mode: 1,
            elapsedSeconds: 10,
            distanceHundredths: 1,
            steps: 20,
            remoteButton: 0
        ))
        bytes[18] ^= 0xFF

        #expect(throws: WalkingPadProtocolError.self) {
            try WalkingPadStatus.parse(Data(bytes))
        }
    }

    @Test func parsesDeviceProfile() throws {
        var bytes: [UInt8] = [
            0xF8, 0xA6,
            0x00,
            0x00, 0x00, 0x00,
            0x00,
            0x2D,
            0x0A,
            0x01,
            0x02,
            0x1F,
            0x00,
            0x00,
            0x00, 0x00, 0x00, 0x00, 0x00,
            0xFD
        ]
        bytes[18] = WalkingPadPacket.checksum(for: bytes)

        let profile = try WalkingPadProfile.parse(Data(bytes))

        #expect(profile.maximumSpeedKilometersPerHour == 4.5)
        #expect(profile.maximumSpeedTenths == 45)
        #expect(profile.startSpeedKilometersPerHour == 1.0)
        #expect(profile.automaticStart)
        #expect(profile.sensitivity == 2)
        #expect(profile.displayMask == 0x1F)
        #expect(!profile.childLock)
        #expect(!profile.usesMiles)
    }

    @Test func accumulatesDistanceWithoutCountingDuplicateSamples() {
        let first = WalkingPadCounterSample(
            distanceHundredths: 42,
            elapsedSeconds: 123,
            steps: 1_000
        )
        let initial = WalkingPadDistanceAccumulator.update(previous: nil, current: first)

        #expect(initial.addedDistanceHundredths == 42)
        #expect(initial.startedNewSession)

        let duplicate = WalkingPadDistanceAccumulator.update(
            previous: initial.cursor,
            current: first
        )
        #expect(duplicate.addedDistanceHundredths == 0)

        let later = WalkingPadCounterSample(
            distanceHundredths: 45,
            elapsedSeconds: 131,
            steps: 1_080
        )
        let progress = WalkingPadDistanceAccumulator.update(
            previous: duplicate.cursor,
            current: later
        )
        #expect(progress.addedDistanceHundredths == 3)
        #expect(!progress.startedNewSession)
    }

    @Test func recognizesAResetDeviceSession() {
        let previous = WalkingPadCounterSample(
            distanceHundredths: 42,
            elapsedSeconds: 123,
            steps: 1_000
        )
        let newSession = WalkingPadCounterSample(
            distanceHundredths: 1,
            elapsedSeconds: 3,
            steps: 20
        )
        let candidate = WalkingPadDistanceAccumulator.update(
            previous: previous,
            current: newSession
        )

        #expect(candidate.addedDistanceHundredths == 0)
        #expect(candidate.cursor == previous)
        #expect(candidate.pendingReset == newSession)

        let confirmedSession = WalkingPadCounterSample(
            distanceHundredths: 2,
            elapsedSeconds: 5,
            steps: 40
        )
        let update = WalkingPadDistanceAccumulator.update(
            previous: candidate.cursor,
            pendingReset: candidate.pendingReset,
            current: confirmedSession
        )

        #expect(update.addedDistanceHundredths == 2)
        #expect(update.cursor == confirmedSession)
        #expect(update.pendingReset == nil)
        #expect(update.startedNewSession)
    }

    @Test func ignoresAnIsolatedCounterRegression() {
        let previous = WalkingPadCounterSample(
            distanceHundredths: 42,
            elapsedSeconds: 123,
            steps: 1_000
        )
        let inconsistent = WalkingPadCounterSample(
            distanceHundredths: 41,
            elapsedSeconds: 124,
            steps: 1_010
        )
        let update = WalkingPadDistanceAccumulator.update(
            previous: previous,
            current: inconsistent
        )

        #expect(update.addedDistanceHundredths == 0)
        #expect(update.cursor == previous)
        #expect(!update.startedNewSession)
    }

    @Test func doesNotTreatRegressingStatusCountersAsANewSession() {
        let previous = WalkingPadCounterSample(
            distanceHundredths: 42,
            elapsedSeconds: 123,
            steps: 1_000
        )
        let delayed = WalkingPadCounterSample(
            distanceHundredths: 42,
            elapsedSeconds: 122,
            steps: 999
        )
        let update = WalkingPadDistanceAccumulator.update(
            previous: previous,
            current: delayed
        )

        #expect(update.addedDistanceHundredths == 0)
        #expect(update.cursor == previous)
        #expect(update.pendingReset == nil)
        #expect(!update.startedNewSession)
    }

    @Test func keepsCountingWhenOnlyTheStepCounterResets() {
        let previous = WalkingPadCounterSample(
            distanceHundredths: 42,
            elapsedSeconds: 123,
            steps: 1_000
        )
        let current = WalkingPadCounterSample(
            distanceHundredths: 45,
            elapsedSeconds: 131,
            steps: 20
        )
        let update = WalkingPadDistanceAccumulator.update(
            previous: previous,
            current: current
        )

        #expect(update.addedDistanceHundredths == 3)
        #expect(update.cursor == current)
        #expect(update.pendingReset == nil)
        #expect(!update.startedNewSession)
    }

    private func makeStatusPacket(
        state: UInt8,
        speedTenths: UInt8,
        mode: UInt8,
        elapsedSeconds: Int,
        distanceHundredths: Int,
        steps: Int,
        remoteButton: UInt8
    ) -> Data {
        var bytes: [UInt8] = [
            0xF8, 0xA2, state, speedTenths, mode,
            UInt8((elapsedSeconds >> 16) & 0xFF),
            UInt8((elapsedSeconds >> 8) & 0xFF),
            UInt8(elapsedSeconds & 0xFF),
            UInt8((distanceHundredths >> 16) & 0xFF),
            UInt8((distanceHundredths >> 8) & 0xFF),
            UInt8(distanceHundredths & 0xFF),
            UInt8((steps >> 16) & 0xFF),
            UInt8((steps >> 8) & 0xFF),
            UInt8(steps & 0xFF),
            0x00,
            0x00,
            remoteButton,
            0x00,
            0x00,
            0xFD
        ]
        bytes[18] = WalkingPadPacket.checksum(for: bytes)
        return Data(bytes)
    }

    private var reportedFragmentedStatusPacket: Data {
        Data([
            0xF8, 0xA2, 0x05,
            0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xA9, 0xFD
        ])
    }

}
