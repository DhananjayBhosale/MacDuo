import Foundation

/// A killed update helper never runs its cleanup. At launch, Mac Duo removes the
/// leftovers of such a job, but never the only remaining copy of the user's app.
public enum UpdateSweep {
    public static let minimumAge: TimeInterval = 24*60*60

    public static func shouldRemove(age: TimeInterval, parentAlive: Bool,
                                    holdsBackup: Bool, installedAppExists: Bool) -> Bool {
        age >= minimumAge && !parentAlive && (!holdsBackup || installedAppExists)
    }

    /// Newest first, so a bounded scan always sees the job that matters now.
    public static func newestFirst(_ folders: [(url: URL, created: Date)]) -> [URL] {
        folders.sorted { $0.created > $1.created }.map(\.url)
    }
}
