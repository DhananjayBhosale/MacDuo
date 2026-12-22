import Foundation

/// When to try opening the lid sensor again after an open or a read failed.
/// Quick first retries cover a sensor that answers late after wake; later
/// retries stay slow so a Mac without the sensor does almost no work.
public enum SensorRetry {
    public static let schedule: [TimeInterval] = [0.25, 1, 2]
    public static let steady: TimeInterval = 5

    public static func delay(attempt: Int) -> TimeInterval {
        schedule.indices.contains(attempt) ? schedule[attempt] : steady
    }
}

/// Decides what following does when lid readings stop. A short gap keeps Mac
/// Duo on with the desktop clear; only a sustained outage turns it off.
public struct SensorWatch {
    public enum Phase: Equatable, Sendable { case fresh, waiting, failed }

    /// Readings older than this no longer describe the lid.
    public static let gap: TimeInterval = 1
    /// How long Mac Duo stays on and waits for the sensor before it turns off.
    public static let sustainedFailure: TimeInterval = 30

    public private(set) var waitingSince: TimeInterval?

    public init() {}
    public mutating func reset() { waitingSince = nil }

    /// `lastReadingAt` is the time of the last valid angle, or nil when the
    /// latest report was a failure.
    public mutating func evaluate(lastReadingAt: TimeInterval?, now: TimeInterval) -> Phase {
        if let last = lastReadingAt, now-last <= Self.gap, now >= last {
            waitingSince = nil
            return .fresh
        }
        let since = waitingSince ?? now
        waitingSince = since
        return now-since >= Self.sustainedFailure ? .failed : .waiting
    }
}

/// Allows a small number of automatic restarts in a time window, so a
/// transient failure restarts quietly but a repeating one still stops.
public struct RetryBudget {
    public let limit: Int
    public let window: TimeInterval
    private var attempts: [TimeInterval] = []

    public init(limit: Int, window: TimeInterval) {
        self.limit = max(0, limit)
        self.window = max(0, window)
    }

    /// Records a failure at `now` and returns true when another restart is allowed.
    public mutating func allow(at now: TimeInterval) -> Bool {
        attempts.removeAll { now-$0 > window || $0 > now }
        guard attempts.count < limit else { return false }
        attempts.append(now)
        return true
    }

    public mutating func reset() { attempts.removeAll() }
}
