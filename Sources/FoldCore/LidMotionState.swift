import Foundation

/// Keeps a dwell and its resting-angle reference together across display changes.
public struct LidMotionState {
    private var stillness = LidStillness()
    private var motionReference = LidMotionReference()

    public init() {}
    public var isStill: Bool { stillness.isStill }

    public mutating func reset() { self = Self() }

    @discardableResult
    public mutating func observe(angle: Double?, at now: TimeInterval,
                                 delay: TimeInterval = 2, clearWhenStill: Bool,
                                 displayAvailable: Bool) -> Bool {
        guard displayAvailable else { reset(); return false }
        let settled = stillness.observe(angle: angle, at: now, delay: delay)
        motionReference.observe(angle: angle, isStill: settled, clearWhenStill: clearWhenStill)
        return settled
    }

    public func reference(clearAngle: Double) -> Double {
        motionReference.reference(clearAngle: clearAngle)
    }
}
