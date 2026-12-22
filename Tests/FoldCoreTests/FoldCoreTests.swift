import Testing
@testable import FoldCore

@Test func sensorReportsRejectMalformedAndImpossibleValues() {
    #expect(FoldMath.decodeReport([1,120,0]) == 120)
    #expect(FoldMath.decodeReport([1,0,0]) == 0)
    #expect(FoldMath.decodeReport([1,180,0]) == 180)
    #expect(FoldMath.decodeReport([1,120]) == nil)
    #expect(FoldMath.decodeReport([2,120,0]) == nil)
    #expect(FoldMath.decodeReport([1,255,255]) == nil)
}
@Test func desktopIsUnmodifiedAboveClearAngleAndVanishesAtClosed() {
    for clear in stride(from:60.0,through:140.0,by:5) {
        #expect(FoldVisualState.at(angle:clear,reference:clear).isClear)
        #expect(FoldVisualState.at(angle:180,reference:clear).isClear)
        #expect(FoldVisualState.at(angle:5,reference:clear).progress == 1)
        #expect(FoldVisualState.at(angle:0,reference:clear).progress == 1)
        var previous = 1.0
        for angle in stride(from:0.0,through:180.0,by:0.5) {
            let next = FoldVisualState.at(angle:angle,reference:clear).progress
            #expect((0...1).contains(next));#expect(next <= previous)
            previous = next
        }
    }
}
@Test func invalidNumbersFailOpen() {
    #expect(FoldVisualState.at(angle:.nan,reference:105).isClear)
    #expect(FoldVisualState.at(angle:45,reference:.infinity).isClear)
    var animation = FoldVisualAnimation()
    #expect(animation.sample(target:FoldVisualState.at(angle:60,reference:105),at:.nan).isClear)
}
