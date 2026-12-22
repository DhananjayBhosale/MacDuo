import Testing
@testable import FoldCore

@Test func highRefreshRequiresDisplayPowerAndMotion() {
    #expect(FoldFramePacing.rate(maximum:120,externalPower:true,lowPower:false,thermalPressure:false,moving:true) == 120)
    #expect(FoldFramePacing.rate(maximum:60,externalPower:true,lowPower:false,thermalPressure:false,moving:true) == 60)
    #expect(FoldFramePacing.rate(maximum:120,externalPower:false,lowPower:false,thermalPressure:false,moving:true) == 60)
    #expect(FoldFramePacing.rate(maximum:120,externalPower:true,lowPower:true,thermalPressure:false,moving:true) == 60)
    #expect(FoldFramePacing.rate(maximum:120,externalPower:true,lowPower:false,thermalPressure:false,moving:false) == 60)
    #expect(FoldFramePacing.rate(maximum:120,externalPower:true,lowPower:false,thermalPressure:true,moving:true) == 30)
    #expect(FoldFramePacing.rate(maximum:48,externalPower:true,lowPower:false,thermalPressure:false,moving:true) == 48)
}

@Test func primingAfterIdlePreservesProgressWithoutJumping() {
    let target = FoldVisualState.at(angle:40,reference:105)
    var animation = FoldVisualAnimation()
    _ = animation.sample(target:target,at:0)
    let before = animation.sample(target:target,at:0.03).progress
    animation.prime(at:5)
    #expect(animation.sample(target:target,at:5).progress == before)
    let after = animation.sample(target:target,at:5.008).progress
    #expect(after > before && after < target.progress)
}

@Test func sharedSamplesDoNotSpeedUpTheAnimation() {
    let target = FoldVisualState.at(angle:40,reference:105)
    var oneView = FoldVisualAnimation(), twoViews = FoldVisualAnimation()
    _ = oneView.sample(target:target,at:0)
    _ = twoViews.sample(target:target,at:0)
    let single = oneView.sample(target:target,at:1.0/60)
    _ = twoViews.sample(target:target,at:1.0/120)
    let shared = twoViews.sample(target:target,at:1.0/60)
    #expect(abs(single.progress-shared.progress) < 1e-9)
    #expect(abs(single.defocus-shared.defocus) < 1e-9)
}
