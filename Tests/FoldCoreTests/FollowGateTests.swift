import Testing
@testable import FoldCore

private func inputs(_ change: (inout FollowInputs) -> Void = { _ in }) -> FollowInputs {
    var i = FollowInputs(); i.enabled = true; i.lidAngle = 90; i.liveReference = 105
    change(&i); return i
}

@Test func pausedOrAsleepDoesNothingAndNeverAsksForTheDisplay() {
    for change: (inout FollowInputs) -> Void in [{ $0.enabled = false }, { $0.sessionActive = false },
                                                 { $0.systemAwake = false }, { $0.displayAwake = false }] {
        #expect(FollowGate.step(inputs(change)) { Issue.record("display queried"); return true } == .inactive)
    }
}

/// C-1/N-3: sensor trouble fails open before anything else is considered.
@Test func sensorStatesComeBeforeDisplayAndCapture() {
    #expect(FollowGate.step(inputs { $0.sensor = .waiting; $0.modalOpen = true }) { false } == .waitingForSensor)
    #expect(FollowGate.step(inputs { $0.sensor = .failed }) { true } == .sensorFailed)
}

/// N-12: Mac Duo's own alert hides the overlay.
@Test func anOpenAlertHoldsTheOverlay() {
    #expect(FollowGate.step(inputs { $0.modalOpen = true; $0.overlayVisible = true }) { true } == .modalOpen)
}

@Test func captureStartsJustAboveTheReferenceAndStopsWhenStill() {
    #expect(FollowGate.step(inputs { $0.lidAngle = 118 }) { true } == .follow(capture: true))
    #expect(FollowGate.step(inputs { $0.lidAngle = 119 }) { true } == .idle)
    #expect(FollowGate.step(inputs { $0.lidAngle = nil }) { true } == .idle)
    #expect(FollowGate.step(inputs { $0.clearForStillness = true }) { true } == .idle)
    // A running test always captures; a visible overlay keeps the step alive to clear.
    #expect(FollowGate.step(inputs { $0.lidAngle = 170; $0.demoRunning = true }) { true } == .follow(capture: true))
    #expect(FollowGate.step(inputs { $0.lidAngle = 170; $0.overlayVisible = true }) { true } == .follow(capture: false))
}

/// N-1: clamshell mode while following asks for the display and reports it missing.
@Test func aMissingDisplayIsReportedOnlyWhenNeeded() {
    #expect(FollowGate.step(inputs()) { false } == .needsDisplay)
    #expect(FollowGate.step(inputs { $0.lidAngle = 150 }) { Issue.record("display queried"); return false } == .idle)
    #expect(FollowGate.step(inputs { $0.lidAngle = 150; $0.waitingForDisplay = true }) { true } == .follow(capture: false))
}

/// N-30 and N-25: no silent desktop test, and no status overwrite while waiting.
@Test func testAndStatusRespectWaitingStates() {
    #expect(FollowGate.canTestDesktop(demoRunning:false,checkingPermission:false,waitingForDisplay:false,waitingForSensor:false,sensorMissing:false))
    #expect(!FollowGate.canTestDesktop(demoRunning:false,checkingPermission:false,waitingForDisplay:true,waitingForSensor:false,sensorMissing:false))
    #expect(!FollowGate.canTestDesktop(demoRunning:false,checkingPermission:false,waitingForDisplay:false,waitingForSensor:true,sensorMissing:false))
    #expect(!FollowGate.canTestDesktop(demoRunning:false,checkingPermission:false,waitingForDisplay:false,waitingForSensor:false,sensorMissing:true))
    #expect(FollowGate.stillnessStatus(enabled:true,demoRunning:false,waitingForDisplay:false,waitingForSensor:false,clearForStillness:true) == .still)
    #expect(FollowGate.stillnessStatus(enabled:true,demoRunning:false,waitingForDisplay:false,waitingForSensor:false,clearForStillness:false) == .following)
    #expect(FollowGate.stillnessStatus(enabled:true,demoRunning:false,waitingForDisplay:true,waitingForSensor:false,clearForStillness:false) == nil)
    #expect(FollowGate.stillnessStatus(enabled:true,demoRunning:false,waitingForDisplay:false,waitingForSensor:true,clearForStillness:false) == nil)
    #expect(FollowGate.stillnessStatus(enabled:true,demoRunning:true,waitingForDisplay:false,waitingForSensor:false,clearForStillness:false) == nil)
    #expect(FollowGate.stillnessStatus(enabled:false,demoRunning:false,waitingForDisplay:false,waitingForSensor:false,clearForStillness:false) == nil)
}
