import Foundation

/// What one `AppModel.update()` pass may do, decided from plain values so the
/// order of the checks is testable without a display, sensor or capture stream.
public struct FollowInputs: Sendable {
    public var enabled = false
    public var sessionActive = true
    public var systemAwake = true
    public var displayAwake = true
    public var sensor: SensorWatch.Phase = .fresh
    /// One of Mac Duo's own alerts is open. Capture excludes our windows, so the
    /// overlay would hide the alert.
    public var modalOpen = false
    public var waitingForDisplay = false
    public var demoRunning = false
    public var clearForStillness = false
    public var lidAngle: Double?
    public var liveReference: Double = 105
    public var captureRunning = false
    public var overlayVisible = false

    public init() {}
}

public enum FollowStep: Equatable, Sendable {
    /// Paused, asleep, or another user's session: nothing to do.
    case inactive
    /// The sensor has been silent too long: turn following off.
    case sensorFailed
    /// No fresh readings: keep following on with the desktop clear.
    case waitingForSensor
    /// Hide the overlay until Mac Duo's own alert closes.
    case modalOpen
    /// Nothing to capture or show right now.
    case idle
    /// Capture is wanted but the built-in display is unavailable or mirrored.
    case needsDisplay
    /// Follow the lid; `capture` says whether a live desktop frame is wanted.
    case follow(capture: Bool)
}

public enum FollowGate {
    /// Capture starts a little above the reference so the first frame is ready
    /// before the effect becomes visible.
    public static let captureMargin = 14.0

    public static func wantsCapture(_ i: FollowInputs) -> Bool {
        i.demoRunning || (!i.clearForStillness && (i.lidAngle ?? 180) < i.liveReference+captureMargin)
    }

    /// `displayAvailable` is asked only when the step depends on it.
    public static func step(_ i: FollowInputs, displayAvailable: () -> Bool) -> FollowStep {
        guard i.enabled, i.sessionActive, i.systemAwake, i.displayAwake else { return .inactive }
        switch i.sensor {
        case .failed: return .sensorFailed
        case .waiting: return .waitingForSensor
        case .fresh: break
        }
        if i.modalOpen { return .modalOpen }
        let capture = wantsCapture(i)
        guard capture || i.captureRunning || i.overlayVisible || i.waitingForDisplay else { return .idle }
        guard displayAvailable() else { return .needsDisplay }
        return .follow(capture: capture)
    }

    /// The desktop test only makes sense while the effect can show (N-30).
    public static func canTestDesktop(demoRunning: Bool, checkingPermission: Bool, waitingForDisplay: Bool,
                                      waitingForSensor: Bool, sensorMissing: Bool) -> Bool {
        !demoRunning && !checkingPermission && !waitingForDisplay && !waitingForSensor && !sensorMissing
    }

    public enum StillnessStatus: Equatable, Sendable { case following, still }

    /// The following status, or nil when another message owns the status line:
    /// a running test, or waiting for the display or the sensor (N-25, N-30).
    public static func stillnessStatus(enabled: Bool, demoRunning: Bool, waitingForDisplay: Bool,
                                       waitingForSensor: Bool, clearForStillness: Bool) -> StillnessStatus? {
        guard enabled, !demoRunning, !waitingForDisplay, !waitingForSensor else { return nil }
        return clearForStillness ? .still : .following
    }
}
