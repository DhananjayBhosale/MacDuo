import Testing
@testable import FoldCore

@Test func sensorRetriesQuicklyThenSettlesToASlowSteadyPace() {
    #expect((0..<6).map(SensorRetry.delay(attempt:)) == [0.25, 1, 2, 5, 5, 5])
    #expect(SensorRetry.delay(attempt: -1) == 5)
    #expect(SensorRetry.delay(attempt: 1_000) == 5)
}

/// C-1: a short outage keeps following on with the desktop clear, and fresh
/// readings resume it. Only a sustained outage turns Mac Duo off.
@Test func aShortSensorOutageWaitsAndResumes() {
    var watch = SensorWatch()
    let r1 = watch.evaluate(lastReadingAt: 10, now: 10.5); #expect(r1 == .fresh)
    let r2 = watch.evaluate(lastReadingAt: nil, now: 10.6); #expect(r2 == .waiting)     // A failed read.
    let r3 = watch.evaluate(lastReadingAt: 10, now: 25); #expect(r3 == .waiting)
    let r4 = watch.evaluate(lastReadingAt: 25.2, now: 25.3); #expect(r4 == .fresh)       // Recovered.
    #expect(watch.waitingSince == nil)
    // A new outage starts a new clock.
    let r5 = watch.evaluate(lastReadingAt: 25.2, now: 30); #expect(r5 == .waiting)
    let r6 = watch.evaluate(lastReadingAt: 25.2, now: 59.9); #expect(r6 == .waiting)
    let r7 = watch.evaluate(lastReadingAt: 25.2, now: 60); #expect(r7 == .failed)
}

/// N-3: after wake, or on Enable, the outage clock starts when waiting begins,
/// not at the last reading before sleep.
@Test func theOutageClockStartsWhenWaitingBegins() {
    var watch = SensorWatch()
    let r8 = watch.evaluate(lastReadingAt: 0, now: 5_000); #expect(r8 == .waiting)
    let r9 = watch.evaluate(lastReadingAt: 0, now: 5_029); #expect(r9 == .waiting)
    watch.reset()
    let r10 = watch.evaluate(lastReadingAt: nil, now: 5_040); #expect(r10 == .waiting)
    let r11 = watch.evaluate(lastReadingAt: 5_041, now: 5_041.1); #expect(r11 == .fresh)
    // A reading from the future (clock change) is not trusted as fresh.
    let r12 = watch.evaluate(lastReadingAt: 6_000, now: 5_050); #expect(r12 == .waiting)
}

/// C-7: two quiet capture restarts per minute, then stop.
@Test func captureRestartsAreBoundedPerWindow() {
    var budget = RetryBudget(limit: 2, window: 60)
    let r13 = budget.allow(at: 0); #expect(r13)
    let r14 = budget.allow(at: 10); #expect(r14)
    let r15 = budget.allow(at: 20); #expect(!r15)
    let r16 = budget.allow(at: 70.5); #expect(r16)     // Both earlier failures left the window.
    let r17 = budget.allow(at: 71); #expect(r17)
    let r18 = budget.allow(at: 72); #expect(!r18)
    budget.reset()
    let r19 = budget.allow(at: 73); #expect(r19)
    var none = RetryBudget(limit: 0, window: 60)
    let r20 = none.allow(at: 0); #expect(!r20)
}
