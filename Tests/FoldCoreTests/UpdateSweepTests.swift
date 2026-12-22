import Foundation
import Testing
@testable import FoldCore

@Test func onlyOldAbandonedJobsAreSweptAndNeverTheOnlyAppCopy() {
    let day = UpdateSweep.minimumAge
    #expect(UpdateSweep.shouldRemove(age:day,parentAlive:false,holdsBackup:false,installedAppExists:true))
    #expect(UpdateSweep.shouldRemove(age:day,parentAlive:false,holdsBackup:true,installedAppExists:true))
    #expect(!UpdateSweep.shouldRemove(age:day-1,parentAlive:false,holdsBackup:false,installedAppExists:true))
    #expect(!UpdateSweep.shouldRemove(age:day*3,parentAlive:true,holdsBackup:false,installedAppExists:true))
    // A failed restore left the previous app only in the staging folder.
    #expect(!UpdateSweep.shouldRemove(age:day*30,parentAlive:false,holdsBackup:true,installedAppExists:false))
}

@Test func jobFoldersAreScannedNewestFirst() {
    let old = URL(fileURLWithPath:"/tmp/old"), new = URL(fileURLWithPath:"/tmp/new"), mid = URL(fileURLWithPath:"/tmp/mid")
    let sorted = UpdateSweep.newestFirst([(old,Date(timeIntervalSince1970:1)),(new,Date(timeIntervalSince1970:3)),(mid,Date(timeIntervalSince1970:2))])
    #expect(sorted == [new,mid,old])
}
