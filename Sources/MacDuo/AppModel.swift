import AppKit
import SwiftUI
import MetalKit
import Carbon
import FoldCore
import ScreenCaptureKit
import OSLog
import IOKit.ps
import ServiceManagement

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { L10n.text(rawValue.capitalized) }
    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
    var native: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named:.aqua)
        case .dark: return NSAppearance(named:.darkAqua)
        }
    }
}

/// The 30 Hz lid readout lives apart from `AppModel`, so a moving lid redraws
/// only the views that show the angle instead of the whole settings panel.
@MainActor final class LidReadout: ObservableObject {
    @Published fileprivate(set) var angle: Double?
    @Published fileprivate(set) var sensorAvailable = false
    /// The angle the effect starts from, when a resting angle below "Clears at" sets it.
    @Published fileprivate(set) var effectStart: Double?
}

@MainActor final class AppModel: ObservableObject {
    private(set) var lidAngle: Double?
    let readout = LidReadout()
    @Published var enabled = false
    @Published var checkingPermission = false
    @Published var status = L10n.text("Preview is ready. Enable Mac Duo to use your desktop.")
    @Published var hasPermission = CGPreflightScreenCaptureAccess()
    @Published var followLid = UserDefaults.standard.object(forKey:"followLid") as? Bool ?? true {
        didSet { UserDefaults.standard.set(followLid,forKey:"followLid") }
    }
    @Published var appearance = AppAppearance(rawValue:UserDefaults.standard.string(forKey:"appearance") ?? "system") ?? .system {
        didSet {
            UserDefaults.standard.set(appearance.rawValue,forKey:"appearance")
            NSApp.appearance = appearance.native
        }
    }
    /// The menu bar icon is optional. Hiding it never changes following or capture;
    /// reopening Mac Duo from Applications or Spotlight always restores this window.
    @Published var showInMenuBar = UserDefaults.standard.object(forKey:"showInMenuBar") as? Bool ?? true {
        didSet {
            guard oldValue != showInMenuBar else { return }
            UserDefaults.standard.set(showInMenuBar,forKey:"showInMenuBar")
            menuBarVisibilityChanged?(showInMenuBar)
        }
    }
    /// Choosing an effect only saves and redraws. It never starts a full-screen demo.
    @Published var effect = FoldEffect.resolve(persisted:UserDefaults.standard.string(forKey:"effect")) {
        didSet {
            guard oldValue != effect else { return }
            UserDefaults.standard.set(effect.persistedIdentifier,forKey:"effect")
            wakePreview()
            update()
        }
    }
    @Published var previewAngle = 72.0
    @Published var clearAngle = UserDefaults.standard.object(forKey:"clearAngle") as? Double ?? 105 {
        didSet { UserDefaults.standard.set(clearAngle,forKey:"clearAngle");resetStillness();wakePreview();update() }
    }
    @Published var perspective = UserDefaults.standard.object(forKey:"perspective") as? Double ?? 0.7 {
        didSet { UserDefaults.standard.set(perspective,forKey:"perspective") }
    }
    @Published var blur = UserDefaults.standard.object(forKey:"blur") as? Double ?? 0.65 {
        didSet { UserDefaults.standard.set(blur,forKey:"blur") }
    }
    @Published var shadow = UserDefaults.standard.object(forKey:"shadow") as? Double ?? 0.65 {
        didSet { UserDefaults.standard.set(shadow,forKey:"shadow") }
    }
    @Published var clearWhenStill = UserDefaults.standard.object(forKey:"clearWhenStill") as? Bool ?? true {
        didSet {
            if oldValue != clearWhenStill {
                UserDefaults.standard.set(clearWhenStill,forKey:"clearWhenStill")
                resetStillness()
                updateStillnessStatus()
                update()
            }
        }
    }
    private(set) var lidIsStill = false
    @Published var stillnessDelay = UserDefaults.standard.object(forKey:"stillnessDelay") as? Double ?? 2 {
        didSet { UserDefaults.standard.set(stillnessDelay,forKey:"stillnessDelay") }
    }
    @Published var demoRunning = false
    @Published var previewPlaying = false
    /// No reading arrived within a few seconds of launch: this Mac has no usable sensor.
    @Published private(set) var sensorMissing = false
    @Published var overlayVisible = false
    @Published var fps = 60
    @Published var reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let sensor = LidSensor()
    let capture = DesktopCapture()
    let device = MTLCreateSystemDefaultDevice()
    var previewRenderer: FoldRenderer?
    weak var previewView: MTKView?
    private var renderer: FoldRenderer?
    private var panel: OverlayPanel?
    private var metalView: MTKView?
    private var timer: Timer?
    private var enableTask: Task<Void, Never>?
    private let logger = Logger(subsystem:"local.lidflow.mac",category:"lifecycle")
    private var hotKey: EventHotKeyRef?
    private var escapeKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private var localKeyMonitor: Any?
    private var sessionActive = true
    private var systemAwake = true
    private var displayAwake = true
    private var sensorAt: TimeInterval = 0
    private var sensorEverRead = false
    private var sensorWatch = SensorWatch()
    private var captureRestarts = RetryBudget(limit:2,window:60)
    @Published private(set) var waitingForSensor = false
    @Published private(set) var waitingForDisplay = false
    /// Cached so 30 Hz readings need no display enumeration. Refreshed on every
    /// topology change and wake, whether Mac Duo is on or paused.
    private var builtInDisplayAvailable = true
    private var externalPower = false
    private var maximumFPS = 60
    private var sensorPollRate = 0
    private var previewAnimation = FoldVisualAnimation()
    /// Set by the app delegate while the settings window is on screen.
    var settingsVisible = false {
        didSet { if oldValue != settingsVisible { updateRates(at:ProcessInfo.processInfo.systemUptime) } }
    }
    static let resumeKey = "resumeFollowing"
    private var displayGeneration: UInt64 = 0
    private var motion = LidMotionState()
    private var liveAnimation = FoldVisualAnimation()
    private var overlayRevealed = false
    private var powerCheckedAt: TimeInterval = -.infinity
    private var demoStart: TimeInterval?
    private var previewStart: TimeInterval?
    private var idleSince: TimeInterval?
    private var screenID: CGDirectDisplayID?
    private var notifications: [NSObjectProtocol] = []
    private var syntheticCheckPath: String?
    private var presentedFrames = 0
    var showWindow: (() -> Void)?
    var overlayVisibilityChanged: ((Bool) -> Void)?
    var menuBarVisibilityChanged: ((Bool) -> Void)?

    /// Login registration lives in the system, not in our preferences. The switch
    /// reports what macOS actually holds, so a rejected change cannot show as applied.
    /// Read off the launch path: the first value arrives just after launch.
    @Published private(set) var launchAtLogin = false

    func setLaunchAtLogin(_ on: Bool) {
        guard on != launchAtLogin else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            logger.notice("Open at login requested: \(on,privacy:.public)")
        } catch {
            status = L10n.format("Could not change Open at login: %@",error.localizedDescription)
            logger.error("Open at login failed: \(error.localizedDescription,privacy:.public)")
        }
        refreshLaunchAtLogin()
    }

    /// The user can also remove Mac Duo in System Settings. Re-read before showing the state.
    func refreshLaunchAtLogin() {
        Task.detached(priority:.utility) { [weak self] in
            let actual = SMAppService.mainApp.status == .enabled
            await MainActor.run { [weak self] in
                guard let self, self.launchAtLogin != actual else { return }
                self.launchAtLogin = actual
            }
        }
    }

    init() {
        NSApp.appearance = appearance.native
        sensor.onReading = { [weak self] angle in self?.receive(angle) }
        capture.onFirstFrame = { [weak self] in self?.update() }
        capture.onUnavailable = { [weak self] in self?.hideOverlay() }
        capture.onFailure = { [weak self] error in
            guard let self else { return }
            let generation = self.displayGeneration
            self.hideOverlay()
            // ScreenCaptureKit can report the stream failure before AppKit posts
            // the corresponding topology notification. Let that notification run
            // before deciding whether this is a real failure or clamshell mode.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.enabled, generation == self.displayGeneration else { return }
                self.captureFailed(error,format:"Capture stopped: %@")
            }
        }
        installKeyHandlers()
        refreshDisplayAvailability()
        refreshLaunchAtLogin()
        sensor.start()
        updateRates(at:ProcessInfo.processInfo.systemUptime)
        // A Mac without the sensor never sends a reading. Say so before the user
        // tries Enable; a reading that arrives later lifts this again.
        DispatchQueue.main.asyncAfter(deadline:.now()+3) { [weak self] in
            guard let self, !self.sensorEverRead else { return }
            self.sensorMissing = true
            if !self.enabled { self.status = L10n.text("This Mac has no lid angle sensor. Use Replay to try the effects.") }
        }
        observeWorkspace()
    }

    private func receive(_ angle: Double?) {
        let now = ProcessInfo.processInfo.systemUptime
        let angleChanged = lidAngle != angle
        lidAngle = angle
        if angle != nil {
            sensorAt = now
            sensorEverRead = true
            if sensorMissing {
                sensorMissing = false
                if !enabled { status = L10n.text("Preview is ready. Enable Mac Duo to use your desktop.") }
            }
        }
        if angleChanged { readout.angle = angle }
        if readout.sensorAvailable != (angle != nil) { readout.sensorAvailable = angle != nil }
        let settled = motion.observe(angle:angle,at:now,delay:stillnessDelay,
            clearWhenStill:clearWhenStill,displayAvailable:displayUsable)
        let start = enabled && motion.reference(clearAngle:clearAngle) < fixedReference ? liveReference : nil
        if readout.effectStart != start { readout.effectStart = start }
        let stillnessChanged = lidIsStill != settled
        if stillnessChanged {
            lidIsStill = settled
            updateStillnessStatus()
            if enabled && clearWhenStill && !demoRunning {
                logger.notice("Lid stillness changed: \(settled,privacy:.public)")
            }
        }
        // While paused, the preview follows the lid on its own (C-6).
        if angleChanged && !enabled && followLid { wakePreview() }
        // A failed read no longer pauses Mac Duo: `update()` waits for fresh
        // readings with the desktop clear and only stops after a long outage.
        // Keep every freshness/stillness observation, but avoid repeating
        // display discovery for identical 30 Hz sensor reports. The timer
        // still handles deadlines and the missing-report safety check.
        if angleChanged || stillnessChanged || waitingForSensor || angle == nil { update() }
    }

    /// The built-in display can show the effect right now. A closed lid on an
    /// external monitor (clamshell) is not a resting angle, even while paused.
    private var displayUsable: Bool {
        builtInDisplayAvailable && !waitingForDisplay && sessionActive && systemAwake && displayAwake
    }

    private func refreshDisplayAvailability() { builtInDisplayAvailable = liveDisplay() != nil }

    /// Capture errors restart quietly twice a minute; a user stop, or a third
    /// failure, pauses Mac Duo.
    private func captureFailed(_ error: Error, format: String) {
        refreshDisplayAvailability()
        if liveDisplay() == nil { suspendForDisplay();return }
        let failure = error as NSError
        let userStopped = failure.domain == SCStreamErrorDomain && failure.code == SCStreamError.Code.userStopped.rawValue
        if !userStopped && captureRestarts.allow(at:ProcessInfo.processInfo.systemUptime) {
            logger.notice("Capture failed (\(failure.domain,privacy:.public) / \(failure.code)); restarting.")
            update()
            return
        }
        pause(L10n.format(format,error.localizedDescription))
    }

    private var fixedReference: Double { min(140,max(60,clearAngle.isFinite ? clearAngle : 105)) }
    private var liveReference: Double { motion.reference(clearAngle:clearAngle) }

    private var previewState: FoldVisualState {
        if let start = previewStart {
            let t = ProcessInfo.processInfo.systemUptime-start
            if t <= 5 { return .at(angle:demoAngle(t/5),reference:fixedReference) }
        }
        if followLid { return enabled ? liveState : pausedLidState }
        return .at(angle:previewAngle,reference:fixedReference)
    }

    /// While paused, the preview shows what the lid would do to the desktop,
    /// measured from "Clears at". The desktop itself stays untouched.
    private var pausedLidState: FoldVisualState {
        guard let angle = lidAngle else { return .clear }
        return .at(angle:angle,reference:fixedReference)
    }

    /// Both views read the same physical and optical state, including the clear
    /// handoff. While paused, the preview runs its own animation from the lid.
    func animatedState(preview: Bool) -> FoldVisualState? {
        if preview && (!followLid || previewPlaying) { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        if preview && !enabled { return previewAnimation.sample(target:pausedLidState,at:now) }
        let state = liveAnimation.sample(target:overlayVisible ? liveState : .clear,at:now)
        if overlayVisible && overlayRevealed, let panel, panel.alphaValue != CGFloat(state.coverage) {
            panel.alphaValue = state.coverage
        }
        return state
    }

    func wakePreview() {
        let now = ProcessInfo.processInfo.systemUptime
        if !overlayVisible { liveAnimation.prime(at:now) }
        if previewView?.isPaused != false { previewAnimation.prime(at:now) }
        if let previewView { previewRenderer?.wake(previewView) }
    }

    /// The display rate follows the motion, and the sensor is read fast only
    /// while the effect can be on screen: 30 Hz while following or while the
    /// window shows the preview, and 4 Hz when nothing watches the lid.
    private func updateRates(at now: TimeInterval) {
        let info = ProcessInfo.processInfo
        if enabled && now-powerCheckedAt >= 2 {
            powerCheckedAt = now
            if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
                externalPower = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? == kIOPSACPowerValue
            } else { externalPower = false }
            maximumFPS = builtInScreen()?.maximumFramesPerSecond ?? 60
        }
        let rate = FoldFramePacing.rate(maximum:maximumFPS,externalPower:externalPower,
            lowPower:info.isLowPowerModeEnabled,
            thermalPressure:info.thermalState == .serious || info.thermalState == .critical,
            moving:demoRunning || !lidIsStill)
        if fps != rate {
            fps = rate
            logger.debug("Motion refresh cap: \(rate) Hz; capture stays at most 60 Hz.")
        }
        if metalView?.preferredFramesPerSecond != rate { metalView?.preferredFramesPerSecond = rate }
        let polling = overlayVisible || demoRunning || capture.isRunning ? rate : (enabled || settingsVisible ? 30 : 4)
        if sensorPollRate != polling {
            sensorPollRate = polling
            sensor.setPollingRate(polling)
            logger.notice("Lid sensor polling: \(polling) Hz.")
        }
    }

    /// The 10 Hz safety timer runs only while following or while Replay plays.
    private func refreshTimer() {
        let needed = enabled || previewPlaying
        if needed && timer == nil {
            let timer = Timer(timeInterval:0.1,repeats:true) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
            timer.tolerance = 0.02
            RunLoop.main.add(timer,forMode:.common)
            self.timer = timer
        } else if !needed, let timer {
            timer.invalidate()
            self.timer = nil
        }
    }

    func uniforms(preview: Bool) -> FoldUniforms {
        var u = FoldUniforms()
        let visual = preview ? previewState : liveState
        u.progress = Float(visual.progress);u.defocus = Float(visual.defocus);u.tilt = Float(visual.tilt)
        u.referenceAngle = Float(visual.referenceAngle)
        u.perspective = Float(perspective);u.blur = Float(blur);u.shadow = Float(shadow)
        u.fadeOnly = reducedMotion ? 1 : 0
        u.effect = effect.shaderIndex // The desktop and its preview always share one selection.
        return u
    }

    private var demoDuration: Double { syntheticCheckPath == nil ? 8 : 20 }

    var liveProgress: Double { liveState.progress }

    private var liveState: FoldVisualState {
        guard enabled,sessionActive,systemAwake,displayAwake,!waitingForSensor,!waitingForDisplay else { return .clear }
        if let start = demoStart {
            let t = min(1,(ProcessInfo.processInfo.systemUptime-start)/demoDuration)
            return .at(angle:demoAngle(t),reference:fixedReference)
        }
        if shouldClearForStillness { return .clear }
        guard let angle = lidAngle else { return .clear }
        return .at(angle:angle,reference:liveReference)
    }

    private func demoAngle(_ t: Double) -> Double { clearAngle + 8 - sin(min(1,max(0,t)) * .pi) * (clearAngle-12) }

    private var shouldClearForStillness: Bool { clearWhenStill && lidIsStill && !demoRunning }

    private func resetStillness() { motion.reset(); lidIsStill = false }

    private func updateStillnessStatus() {
        switch FollowGate.stillnessStatus(enabled:enabled,demoRunning:demoRunning,waitingForDisplay:waitingForDisplay,
                                          waitingForSensor:waitingForSensor,clearForStillness:shouldClearForStillness) {
        case .still: status = L10n.text("Lid is still. Move it to animate again.")
        case .following: status = L10n.text("Following your lid. Close it gently to see the effect.")
        case nil: break
        }
    }

    func enable(startDesktopTest: Bool = false) {
        guard !checkingPermission else { return }
        guard device != nil else { status = L10n.text("This Mac does not have a supported Metal GPU.");return }
        guard !sensorMissing else {
            sensor.retryNow()
            status = L10n.text("This Mac has no lid angle sensor. Use Replay to try the effects.")
            return
        }
        // A sensor that stopped answering (for example after wake) gets another
        // try; following then waits for it with the desktop clear.
        if lidAngle == nil { sensor.retryNow() }
        checkingPermission = true
        status = L10n.text("Checking screen access…")
        enableTask = Task { [weak self] in
            guard let self else { return }
            defer { self.checkingPermission = false }
            do {
                // Ask the API we actually use. Core Graphics preflight can retain an old
                // permission result and must not block an otherwise authorized SCK session.
                try await capture.verifyAccess()
                guard !Task.isCancelled else { return }
                self.hasPermission = true
                self.enabled = true
                UserDefaults.standard.set(true,forKey:Self.resumeKey)
                self.sensorWatch.reset();self.captureRestarts.reset()
                self.status = L10n.text("Following your lid. Close it gently to see the effect.")
                self.updateStillnessStatus()
                if !self.registerPauseShortcut() {
                    self.status = L10n.text("Global pause shortcut unavailable. Esc will remain available during the effect.")
                }
                self.logger.notice("Enable succeeded: ScreenCaptureKit access verified.")
                // Enabling in clamshell mode must say so at once (N-1).
                self.refreshDisplayAvailability()
                if self.liveDisplay() == nil { self.suspendForDisplay() }
                if startDesktopTest { self.beginDesktopTest() } else { self.update() }
            } catch {
                guard !Task.isCancelled else { return }
                self.enabled = false
                let failure = error as NSError
                if failure.domain == SCStreamErrorDomain && failure.code == SCStreamError.Code.userDeclined.rawValue {
                    self.hasPermission = false
                    self.status = L10n.text("Screen access was not accepted.")
                } else {
                    self.status = L10n.format("Could not enable screen capture: %@",error.localizedDescription)
                }
                self.logger.error("Enable failed: \(failure.domain,privacy:.public) / \(failure.code)")
            }
        }
    }

    func pause(_ message: String = L10n.text("Paused. Your desktop is clear.")) {
        logger.notice("Following paused: \(message,privacy:.public)")
        enableTask?.cancel();enableTask = nil;checkingPermission = false
        if let path = syntheticCheckPath {
            let report: [String:Any] = ["generatedArtworkOnly":true,"screenCaptureStarted":capture.isRunning,
                "drawnFrames":renderer?.drawnFrames ?? 0,"presentedFrames":presentedFrames,
                "skippedFrames":renderer?.skippedFrames ?? 0,"preferredFPS":metalView?.preferredFramesPerSecond ?? 0,
                "stopReason":message,"overlayWasVisible":overlayVisible,"gpuTimeMS":renderer?.lastGPUTimeMS ?? 0]
            if let data = try? JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]) {
                try? data.write(to:URL(fileURLWithPath:path))
            }
            syntheticCheckPath = nil
            renderer?.reportsEveryPresentation = false
        }
        enabled = false;waitingForDisplay = false;waitingForSensor = false;demoStart = nil;demoRunning = false
        sensorWatch.reset()
        hideOverlay();capture.stop();status = message
        unregisterPauseShortcut()
        readout.effectStart = nil
        updateRates(at:ProcessInfo.processInfo.systemUptime)
        refreshTimer()
    }

    /// A pause the user asked for. Mac Duo then also stays off at the next launch.
    func userPause(_ message: String = L10n.text("Paused. Your desktop is clear.")) {
        UserDefaults.standard.set(false,forKey:Self.resumeKey)
        pause(message)
    }

    /// If Mac Duo was on when it last quit, turn it back on. Only when Screen
    /// Recording is already allowed, so a launch never shows a permission prompt.
    func resumeFollowingIfItWasOn() {
        guard UserDefaults.standard.bool(forKey:Self.resumeKey), !enabled else { return }
        guard CGPreflightScreenCaptureAccess() else {
            logger.notice("Not resuming following: Screen Recording is not allowed yet.")
            return
        }
        logger.notice("Resuming following, as it was on when Mac Duo quit.")
        enable()
    }

    /// The short footer status links here; the dialog holds every step.
    func showScreenAccessHelp() {
        let alert = NSAlert()
        alert.messageText = L10n.text("Allow Screen Recording for Mac Duo")
        alert.informativeText = L10n.text("1. Turn on Screen Recording for the Mac Duo copy in Applications.\n2. Quit Mac Duo and open it again.\n3. If Mac Duo was already allowed for an older copy, remove that entry and add the current app.")
        alert.addButton(withTitle:L10n.text("Open System Settings"))
        alert.addButton(withTitle:L10n.text("Cancel"))
        NSApp.activate(ignoringOtherApps:true)
        if alert.runModal() == .alertFirstButtonReturn { openPrivacy() }
    }

    func playPreview() {
        previewStart = ProcessInfo.processInfo.systemUptime;previewPlaying = true
        refreshTimer()
    }

    /// Off while the effect cannot show: the test would run silently (N-30).
    var canTestDesktop: Bool {
        FollowGate.canTestDesktop(demoRunning:demoRunning,checkingPermission:checkingPermission,
            waitingForDisplay:waitingForDisplay,waitingForSensor:waitingForSensor,sensorMissing:sensorMissing)
    }

    func testDesktop() {
        guard canTestDesktop else { return }
        if !enabled { enable(startDesktopTest:true);return }
        beginDesktopTest()
    }

    private func beginDesktopTest() {
        guard !waitingForDisplay, !waitingForSensor, lidAngle != nil else { return }
        demoStart = ProcessInfo.processInfo.systemUptime;demoRunning = true
        status = L10n.text("Eight-second desktop test. Press Esc to stop.")
        update()
    }

    /// Exercises the real overlay with generated pixels. Never requests or starts screen capture.
    func checkOverlay(output: String) {
        do {
            guard let screen = builtInScreen(), let device else { throw AppError.message(L10n.text("Built-in display or GPU unavailable.")) }
            try prepareOverlay(on:screen)
            let factory = try FoldRenderer(device:device)
            capture.frames.put(try factory.makeSyntheticFrame())
            syntheticCheckPath = output;presentedFrames = 0
            renderer?.reportsEveryPresentation = true
            enabled = true;demoStart = ProcessInfo.processInfo.systemUptime;demoRunning = true
            status = L10n.text("Testing the overlay with generated artwork. Esc stops the test.")
            update()
        } catch { pause(error.localizedDescription) }
    }

    func openPrivacy() {
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    private func builtInScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(n.uint32Value) != 0 && CGDisplayIsActive(n.uint32Value) != 0
        }
    }

    private func liveDisplay() -> (screen: NSScreen, id: CGDirectDisplayID)? {
        guard let screen = builtInScreen(),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              CGDisplayIsInMirrorSet(number.uint32Value) == 0 else { return nil }
        return (screen,number.uint32Value)
    }

    private func suspendForDisplay() {
        hideOverlay()
        if capture.isRunning { capture.stop() }
        guard !waitingForDisplay else { return }
        waitingForDisplay = true
        resetStillness()
        status = L10n.text("Waiting for an active, unmirrored built-in display. Following will resume automatically.")
        logger.notice("Built-in display unavailable or mirrored: effect suspended; following remains enabled.")
    }

    private func prepareOverlay(on screen: NSScreen) throws {
        guard let device else { throw AppError.message(L10n.text("Metal is unavailable.")) }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        if screenID != displayID || panel?.frame != screen.frame {
            hideOverlay();panel?.close();panel = nil;renderer = nil;metalView = nil;capture.stop()
        }
        screenID = displayID
        guard panel == nil else { return }
        let panel = OverlayPanel(contentRect:screen.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false,screen:screen)
        panel.level = NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.statusWindow))+1)
        panel.isOpaque = true;panel.backgroundColor = .black;panel.hasShadow = false
        panel.ignoresMouseEvents = true;panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary,.ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.setFrame(screen.frame,display:false)
        let renderer = try FoldRenderer(device:device)
        renderer.frames = capture.frames
        renderer.parameters = { [weak self] in self?.uniforms(preview:false) ?? FoldUniforms() }
        renderer.animatedState = { [weak self] in self?.animatedState(preview:false) }
        renderer.onFailure = { [weak self] reason in self?.pause(reason) }
        renderer.onPresented = { [weak self] in
            guard let self, self.enabled, self.overlayVisible, self.capture.frames.hasFrame else { return }
            // Reveal once after texture readiness. Later completions must never
            // undo the animated fade; FoldRenderer discards older generations.
            if !self.overlayRevealed {
                self.overlayRevealed = true
                self.panel?.alphaValue = self.liveAnimation.value.coverage
                self.logger.notice("Overlay texture ready; following the shared transition.")
            }
            self.presentedFrames += 1
        }
        let view = MTKView(frame:NSRect(origin:.zero,size:screen.frame.size),device:device)
        renderer.configure(view);view.isPaused = true
        panel.contentView = view
        self.panel = panel;self.metalView = view;self.renderer = renderer
    }

    private func update() {
        let now = ProcessInfo.processInfo.systemUptime
        defer { refreshTimer() }
        updateRates(at:now)
        if !overlayVisible { liveAnimation.prime(at:now) }
        if let start = previewStart, now-start > 5 {
            // Replay ends on the user's own manual angle, inside the slider's range.
            previewStart = nil;previewPlaying = false;previewAngle = min(140,max(5,previewAngle))
            wakePreview()
        }
        if let start = demoStart, now-start > demoDuration {
            if syntheticCheckPath != nil { pause(L10n.text("Synthetic overlay test completed."));return }
            demoStart = nil;demoRunning = false
            updateStillnessStatus()
            logger.notice("Desktop test completed; overlay is clearing.")
        }
        var inputs = FollowInputs()
        inputs.enabled = enabled;inputs.sessionActive = sessionActive
        inputs.systemAwake = systemAwake;inputs.displayAwake = displayAwake
        if inputs.enabled && sessionActive && systemAwake && displayAwake {
            inputs.sensor = sensorWatch.evaluate(lastReadingAt:lidAngle == nil ? nil : sensorAt,now:now)
        }
        inputs.modalOpen = NSApp.modalWindow != nil
        inputs.waitingForDisplay = waitingForDisplay;inputs.demoRunning = demoRunning
        inputs.clearForStillness = shouldClearForStillness;inputs.lidAngle = lidAngle
        inputs.liveReference = liveReference;inputs.captureRunning = capture.isRunning
        inputs.overlayVisible = overlayVisible
        var live: (screen: NSScreen, id: CGDirectDisplayID)?
        let step = FollowGate.step(inputs) { live = liveDisplay();return live != nil }
        if step != .inactive && inputs.sensor == .fresh && waitingForSensor {
            waitingForSensor = false;updateStillnessStatus()
            logger.notice("Fresh sensor reports received; automatic following resumed.")
        }
        let shouldCapture: Bool
        switch step {
        case .inactive, .idle: return
        case .sensorFailed:
            pause(L10n.text("The lid sensor stopped responding, so Mac Duo is paused. Your desktop is clear."))
            return
        case .waitingForSensor:
            // Delivery gaps and failed reads need not mean the sensor is gone.
            // Fail open once, stay on, and resume when fresh readings arrive.
            if !waitingForSensor {
                waitingForSensor = true
                hideOverlay()
                if capture.isRunning { capture.stop() }
                status = L10n.text("Waiting for the lid sensor. Your desktop is clear.")
                logger.notice("Sensor reports missing: overlay cleared; awaiting fresh readings.")
            }
            return
        case .modalOpen:
            // Mac Duo's own alerts are excluded from capture; never cover them (N-12).
            if overlayVisible { hideOverlay() }
            return
        case .needsDisplay:
            builtInDisplayAvailable = false;suspendForDisplay()
            return
        case .follow(let capture): shouldCapture = capture
        }
        guard let display = live else { return }
        if waitingForDisplay {
            waitingForDisplay = false
            resetStillness()
            updateStillnessStatus()
            logger.notice("Built-in display available: automatic following resumed.")
        }
        let target = liveProgress
        if shouldCapture {
            idleSince = nil
            do { try prepareOverlay(on:display.screen) } catch { pause(error.localizedDescription);return }
            if !capture.isRunning && syntheticCheckPath == nil {
                let width = Int(display.screen.frame.width*display.screen.backingScaleFactor)
                let height = Int(display.screen.frame.height*display.screen.backingScaleFactor)
                let generation = displayGeneration
                Task { [weak self] in
                    guard let self, generation == self.displayGeneration,self.enabled,self.sessionActive,self.systemAwake,self.displayAwake,!self.shouldClearForStillness,
                          !self.waitingForDisplay,ProcessInfo.processInfo.systemUptime-self.sensorAt <= 1 else { return }
                    do { try await self.capture.start(displayID:display.id,width:width,height:height,fps:min(60,self.fps)) }
                    catch {
                        // A capture start can fail just before the topology
                        // notification arrives. Decide after that main-queue turn.
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.enabled, generation == self.displayGeneration else { return }
                            self.captureFailed(error,format:"Cannot capture the desktop: %@")
                        }
                    }
                }
            }
        } else if capture.isRunning {
            if idleSince == nil { idleSince = now }
            if now-(idleSince ?? now) > 1.2 && !overlayVisible { capture.stop() }
        }
        if target > 0.0001, capture.frames.hasFrame {
            if !overlayVisible {
                // Require a working escape route before putting anything over the desktop.
                guard registerEscape() else { pause(L10n.text("Could not register Esc. Close other keyboard utilities and try again."));return }
                renderer?.resetProgress(to:0)
                liveAnimation.reset()
                panel?.alphaValue = 0; overlayRevealed = false
                overlayVisible = true
                overlayVisibilityChanged?(true)
                panel?.orderFrontRegardless()
                // Let MTKView own and retire its drawable. Start with a paused,
                // explicit view draw, then use the display-paced render loop.
                metalView?.isPaused = true
                metalView?.draw()
                // A failed first draw pauses and hides the overlay; keep it paused (N-11).
                if overlayVisible { metalView?.isPaused = false }
            }
        }
        if overlayVisible {
            // Hold the system-wide Esc only while the effect moves or a test runs.
            // A held lid with "Clear when still" off keeps ⌃⌥⌘F and the local Esc (C-9).
            if lidIsStill && !demoRunning { releaseEscape() }
            else if !registerEscape() {
                pause(L10n.text("Could not register Esc. Close other keyboard utilities and try again."));return
            }
        }
        if overlayVisible {
            let state = animatedState(preview:false) ?? .clear
            if !capture.frames.hasFrame {
                hideOverlay()
            } else if target == 0 && state.isClear {
                // Coverage has already reached zero: swapping to the desktop can
                // no longer expose an old or black drawable, even if the GPU is late.
                panel?.alphaValue = 0
                hideOverlay()
                logger.notice("Clear transition finished; overlay handed back to desktop.")
            }
        }
        if shouldClearForStillness && !overlayVisible && capture.isRunning {
            capture.stop(); idleSince = nil
            logger.notice("Stationary lid: overlay cleared and capture stopped.")
        }
    }

    private func hideOverlay() {
        panel?.orderOut(nil);panel?.alphaValue = 0;metalView?.isPaused = true
        metalView?.releaseDrawables()
        overlayVisible = false; overlayRevealed = false
        renderer?.releaseTransientResources()
        liveAnimation.reset()
        overlayVisibilityChanged?(false)
        releaseEscape()
    }

    private func releaseEscape() {
        if let escapeKey { UnregisterEventHotKey(escapeKey);self.escapeKey = nil }
    }

    private func installKeyHandlers() {
        // App-targeted events (including keyboard accessibility tools) can bypass Carbon's
        // global hot-key dispatcher. Handle the same shortcuts in our local event queue.
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let escape = event.keyCode == UInt16(kVK_Escape) && (self.overlayVisible || self.demoRunning)
            let chord = event.keyCode == UInt16(kVK_ANSI_F) && mods == [.control,.option,.command] && self.enabled
            if escape || chord {
                self.userPause(L10n.text("Stopped with the keyboard shortcut. Your desktop is clear."))
                return nil
            }
            return event
        }
        var eventType = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _,_,context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async {
                let model = Unmanaged<AppModel>.fromOpaque(context).takeUnretainedValue()
                guard model.enabled else { return }
                model.userPause(L10n.text("Stopped with the keyboard shortcut. Your desktop is clear."))
            }
            return noErr
        },1,&eventType,context,&hotKeyHandler)
    }

    /// ⌃⌥⌘F belongs to Mac Duo only while it is on, so other apps keep it otherwise (N-29).
    private func registerPauseShortcut() -> Bool {
        if hotKey != nil { return true }
        let id = EventHotKeyID(signature:0x4C464C57,id:1)
        return RegisterEventHotKey(UInt32(kVK_ANSI_F),UInt32(controlKey|optionKey|cmdKey),id,GetApplicationEventTarget(),0,&hotKey) == noErr
    }

    private func unregisterPauseShortcut() {
        if let hotKey { UnregisterEventHotKey(hotKey);self.hotKey = nil }
    }

    private func registerEscape() -> Bool {
        if escapeKey != nil { return true }
        let id = EventHotKeyID(signature:0x4C464C57,id:2)
        return RegisterEventHotKey(UInt32(kVK_Escape),0,id,GetApplicationEventTarget(),0,&escapeKey) == noErr
    }

    private func observeWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter
        notifications.append(nc.addObserver(forName:NSWorkspace.activeSpaceDidChangeNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Drop pixels from the previous Space and resume from a fresh frame.
                // Changing desktops never changes the user's enabled state.
                self.hideOverlay();self.capture.stop()
                self.logger.notice("Desktop changed; following remains enabled: \(self.enabled,privacy:.public).")
                self.update()
            }
        })
        let sleepEvents: [(Notification.Name, Int)] = [
            (NSWorkspace.willSleepNotification,0), (NSWorkspace.screensDidSleepNotification,1),
            (NSWorkspace.sessionDidResignActiveNotification,2)]
        let wakeEvents: [(Notification.Name, Int)] = [
            (NSWorkspace.didWakeNotification,0), (NSWorkspace.screensDidWakeNotification,1),
            (NSWorkspace.sessionDidBecomeActiveNotification,2)]
        for (name,kind) in sleepEvents {
            notifications.append(nc.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if kind == 0 { self.systemAwake = false }
                    if kind == 1 { self.displayAwake = false }
                    if kind == 2 { self.sessionActive = false }
                    self.resetStillness()
                    self.hideOverlay();self.capture.stop();self.sensor.stop()
                }
            })
        }
        for (name,kind) in wakeEvents {
            notifications.append(nc.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if kind == 0 { self.systemAwake = true }
                    if kind == 1 { self.displayAwake = true }
                    if kind == 2 { self.sessionActive = true }
                    // Paired notifications can be lost or arrive out of order.
                    // Re-read the real session and display state on every wake (N-2).
                    self.refreshSystemState()
                    // A display wake must not reactivate another user's session.
                    guard self.systemAwake,self.displayAwake,self.sessionActive else { return }
                    self.lidAngle = nil;self.sensorAt = ProcessInfo.processInfo.systemUptime
                    self.sensorWatch.reset()
                    self.resetStillness();self.updateStillnessStatus()
                    self.sensor.start()
                    self.update()
                }
            })
        }
        notifications.append(NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.displayGeneration &+= 1
                self.capture.invalidateDisplayCache()
                self.hideOverlay();self.capture.stop();self.panel?.close();self.panel = nil;self.screenID = nil
                let wasAvailable = self.builtInDisplayAvailable
                self.refreshDisplayAvailability()
                if wasAvailable != self.builtInDisplayAvailable { self.resetStillness() }
                if self.enabled && !self.builtInDisplayAvailable { self.suspendForDisplay() }
            }
        })
        notifications.append(nc.addObserver(forName:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        })
    }

    /// The session and display state as the system reports it now.
    private func refreshSystemState() {
        if let session = CGSessionCopyCurrentDictionary() as? [String:Any],
           let onConsole = session[kCGSessionOnConsoleKey as String] as? Bool {
            sessionActive = onConsole
        }
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating:0,count:16)
        if CGGetOnlineDisplayList(16,&displays,&count) == .success, count > 0 {
            displayAwake = displays.prefix(Int(count)).contains { CGDisplayIsAsleep($0) == 0 }
        }
        refreshDisplayAvailability()
    }

    func shutdown() {
        pause();sensor.stop();timer?.invalidate()
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
    }
}
