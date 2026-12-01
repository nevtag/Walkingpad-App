import Testing
@testable import WalkingPadCore

struct WalkingPadSpeedRampPlanTests {
    @Test func threeMinuteRampToFivePointFiveUsesExpectedTargets() throws {
        let plan = try WalkingPadSpeedRampPlan(
            targetTenths: 55,
            durationMilliseconds: 180_000
        )

        #expect(plan.startTenths == 28)
        #expect(plan.targetTenths(atElapsedMilliseconds: 0) == 28)
        #expect(plan.targetTenths(atElapsedMilliseconds: 30_000) == 35)
        #expect(plan.targetTenths(atElapsedMilliseconds: 60_000) == 40)
        #expect(plan.targetTenths(atElapsedMilliseconds: 90_000) == 45)
        #expect(plan.targetTenths(atElapsedMilliseconds: 120_000) == 49)
        #expect(plan.targetTenths(atElapsedMilliseconds: 150_000) == 52)
        #expect(plan.targetTenths(atElapsedMilliseconds: 179_999) == 54)
        #expect(plan.targetTenths(atElapsedMilliseconds: 180_000) == 55)
    }

    @Test func rampHasExactEndpointsAndIsMonotonic() throws {
        let plan = try WalkingPadSpeedRampPlan(
            targetTenths: 60,
            durationMilliseconds: 60_000
        )

        #expect(plan.targetTenths(atElapsedMilliseconds: 0) == plan.startTenths)
        #expect(
            plan.targetTenths(atElapsedMilliseconds: plan.durationMilliseconds)
                == plan.targetTenths
        )

        var previous = plan.targetTenths(atElapsedMilliseconds: 0)
        for elapsed in stride(from: 100, through: plan.durationMilliseconds, by: 100) {
            let current = plan.targetTenths(atElapsedMilliseconds: elapsed)
            #expect(current >= previous)
            #expect((plan.startTenths...plan.targetTenths).contains(current))
            previous = current
        }
        #expect(previous == plan.targetTenths)
    }

    @Test func minimumTargetRemainsAtMinimumForWholeRamp() throws {
        let plan = try WalkingPadSpeedRampPlan(
            targetTenths: WalkingPadSpeedControlState.minimumTenths,
            durationMilliseconds: 60_000
        )

        #expect(plan.startTenths == WalkingPadSpeedControlState.minimumTenths)
        #expect(plan.targetTenths(atElapsedMilliseconds: 0) == 5)
        #expect(plan.targetTenths(atElapsedMilliseconds: 30_000) == 5)
        #expect(plan.targetTenths(atElapsedMilliseconds: 60_000) == 5)
    }

    @Test func targetIsFirstReachedAtTheConfiguredDeadline() throws {
        for targetTenths in 6...WalkingPadSpeedControlState.maximumTenths {
            let plan = try WalkingPadSpeedRampPlan(
                targetTenths: targetTenths,
                durationMilliseconds: 60_000
            )

            #expect(
                plan.targetTenths(atElapsedMilliseconds: 59_999)
                    < targetTenths
            )
            #expect(
                plan.targetTenths(atElapsedMilliseconds: 60_000)
                    == targetTenths
            )
        }
    }

    @Test func elapsedTimeIsClampedToPlanBounds() throws {
        let plan = try WalkingPadSpeedRampPlan(
            targetTenths: 55,
            durationMilliseconds: 180_000
        )

        #expect(plan.targetTenths(atElapsedMilliseconds: -1) == plan.startTenths)
        #expect(plan.targetTenths(atElapsedMilliseconds: 180_001) == plan.targetTenths)
        #expect(plan.targetTenths(atElapsedMilliseconds: .max) == plan.targetTenths)
    }

    @Test func rejectsInvalidTargetAndDuration() {
        #expect(throws: WalkingPadSpeedRampPlanError.self) {
            try WalkingPadSpeedRampPlan(targetTenths: 4, durationMilliseconds: 60_000)
        }
        #expect(throws: WalkingPadSpeedRampPlanError.self) {
            try WalkingPadSpeedRampPlan(targetTenths: 61, durationMilliseconds: 60_000)
        }
        #expect(throws: WalkingPadSpeedRampPlanError.self) {
            try WalkingPadSpeedRampPlan(
                targetTenths: 46,
                durationMilliseconds: 60_000,
                maximumTenths: 45
            )
        }
        #expect(throws: WalkingPadSpeedRampPlanError.self) {
            try WalkingPadSpeedRampPlan(targetTenths: 55, durationMilliseconds: 0)
        }
        #expect(throws: WalkingPadSpeedRampPlanError.self) {
            try WalkingPadSpeedRampPlan(targetTenths: 55, durationMilliseconds: -1)
        }
    }
}
