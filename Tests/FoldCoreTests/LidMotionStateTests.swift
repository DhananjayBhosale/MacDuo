import Testing
@testable import FoldCore

private func dwell(_ state: inout LidMotionState, angle: Double, startingAt time: Double,
                   displayAvailable: Bool) {
    for tick in 0...90 {
        state.observe(angle: angle, at: time+Double(tick)/30,
                      clearWhenStill: true, displayAvailable: displayAvailable)
    }
}

@Test func clamshellDwellCannotSuppressTheReopeningEffect() {
    var state = LidMotionState()
    dwell(&state, angle: 110, startingAt: 0, displayAvailable: true)
    #expect(state.isStill)
    #expect(state.reference(clearAngle: 140) == 110)

    // The session stays awake with an external monitor, but the built-in display
    // is unavailable. Its closed-lid reports must not become a resting plane.
    dwell(&state, angle: 0, startingAt: 3.1, displayAvailable: false)
    #expect(!state.isStill)
    #expect(state.reference(clearAngle: 140) == 140)
    for (index, angle) in [30.0, 45, 60, 90, 110].enumerated() {
        state.observe(angle: angle, at: 6.2+Double(index)/10,
                      clearWhenStill: true, displayAvailable: true)
        #expect(!state.isStill)
        #expect(!FoldVisualState.at(angle: angle, reference: state.reference(clearAngle: 140)).isClear)
    }
}

@Test func returningDisplayRequiresANewDwellBeforeRebasing() {
    var state = LidMotionState()
    dwell(&state, angle: 75, startingAt: 0, displayAvailable: true)
    #expect(state.reference(clearAngle: 105) == 75)
    state.observe(angle: 75, at: 3.1, clearWhenStill: true, displayAvailable: false)
    state.observe(angle: 75, at: 3.2, clearWhenStill: true, displayAvailable: true)
    #expect(!state.isStill)
    #expect(state.reference(clearAngle: 105) == 105)
    dwell(&state, angle: 75, startingAt: 3.3, displayAvailable: true)
    #expect(state.isStill)
    #expect(state.reference(clearAngle: 105) == 75)
}

@Test func availableDisplayKeepsTheExistingRestingAngleBehavior() {
    var state = LidMotionState()
    dwell(&state, angle: 90, startingAt: 0, displayAvailable: true)
    state.observe(angle: 88, at: 3.1, clearWhenStill: true, displayAvailable: true)
    #expect(!state.isStill)
    #expect(state.reference(clearAngle: 128.3) == 90)
    let smallMove = FoldVisualState.at(angle: 88, reference: state.reference(clearAngle: 128.3))
    #expect(smallMove.progress > 0 && smallMove.progress < 0.01)
    state.observe(angle: 100, at: 3.2, clearWhenStill: true, displayAvailable: true)
    #expect(FoldVisualState.at(angle: 100, reference: state.reference(clearAngle: 128.3)).isClear)
    state.observe(angle: 100, at: 3.3, clearWhenStill: false, displayAvailable: true)
    #expect(state.reference(clearAngle: 128.3) == 128.3)
}
