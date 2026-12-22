import Foundation
import IOKit.hid
import FoldCore

/// The HID report layout was identified by Sam Henri Gold's LidAngleSensor.
/// This reader performs bounded feature reads on a dedicated queue, never the UI thread.
/// A failed open or a run of failed reads closes the device and retries on
/// `SensorRetry`'s schedule until `stop()`, so a sensor that answers late after
/// wake comes back without a relaunch.
final class LidSensor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.lidflow.sensor", qos: .userInteractive)
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var timer: DispatchSourceTimer?
    private var failures = 0
    private var pollHz = 30
    private var wanted = false
    private var attempt = 0
    private var retryGeneration = 0
    private static let appleVendorID = 0x05AC
    var onReading: ((Double?) -> Void)?

    func setPollingRate(_ rate: Int) {
        let rate = max(1,rate)
        queue.async { [weak self] in
            guard let self, self.pollHz != rate else { return }
            self.pollHz = rate
            self.timer?.schedule(deadline:.now(),repeating:1.0/Double(rate),leeway:self.leeway)
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wanted = true
            self.attempt = 0
            self.open()
        }
    }

    /// Tries once more now, for example when the user asks to enable Mac Duo
    /// while the sensor is unavailable. Does nothing while the sensor is open.
    func retryNow() {
        queue.async { [weak self] in
            guard let self, self.wanted, self.timer == nil else { return }
            self.attempt = 0
            self.open()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wanted = false
            self.retryGeneration &+= 1
            self.cleanUp()
        }
    }

    private var leeway: DispatchTimeInterval { pollHz <= 10 ? .milliseconds(50) : .milliseconds(2) }

    private func open() {
        guard wanted, timer == nil else { return }
        retryGeneration &+= 1
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDDeviceUsagePageKey: 0x20,
                                               kIOHIDDeviceUsageKey: 0x8A] as CFDictionary)
        guard IOHIDManagerOpen(manager, 0) == kIOReturnSuccess else {
            failOpen(); return
        }
        self.manager = manager
        // Prefer Apple's own device, and bind only one that answers with a
        // valid lid report, in case another device shares this sensor usage.
        let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []).sorted { a, b in
            (vendor(a) == Self.appleVendorID ? 0 : 1) < (vendor(b) == Self.appleVendorID ? 0 : 1)
        }
        for candidate in devices where IOHIDDeviceOpen(candidate, 0) == kIOReturnSuccess {
            if let angle = report(from: candidate) {
                bind(candidate, firstAngle: angle)
                return
            }
            IOHIDDeviceClose(candidate, 0)
        }
        failOpen()
    }

    private func bind(_ device: IOHIDDevice, firstAngle: Double) {
        self.device = device
        failures = 0
        attempt = 0
        deliver(firstAngle)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline:.now()+1.0/Double(pollHz),repeating:1.0/Double(pollHz),leeway:leeway)
        timer.setEventHandler { [weak self] in self?.read() }
        self.timer = timer
        timer.resume()
    }

    private func failOpen() {
        cleanUp()
        deliver(nil)
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard wanted else { return }
        let delay = SensorRetry.delay(attempt: attempt)
        attempt += 1
        retryGeneration &+= 1
        let generation = retryGeneration
        queue.asyncAfter(deadline: .now()+delay) { [weak self] in
            guard let self, generation == self.retryGeneration else { return }
            self.open()
        }
    }

    private func vendor(_ device: IOHIDDevice) -> Int? {
        IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int
    }

    private func report(from device: IOHIDDevice) -> Double? {
        var bytes = [UInt8](repeating: 0, count: 8)
        var count = bytes.count
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &bytes, &count) == kIOReturnSuccess else { return nil }
        return FoldMath.decodeReport(Array(bytes.prefix(count)))
    }

    private func read() {
        guard let device else { return }
        if let angle = report(from: device) {
            failures = 0; deliver(angle)
        } else {
            failures += 1
            // About a quarter second of failed reads: report the outage, close
            // the device, and reopen it on the retry schedule.
            if failures >= max(3, pollHz/4) { failOpen() }
        }
    }

    private func deliver(_ angle: Double?) {
        DispatchQueue.main.async { [weak self] in self?.onReading?(angle) }
    }

    private func cleanUp() {
        timer?.cancel(); timer = nil
        if let device { IOHIDDeviceClose(device, 0) }
        if let manager { IOHIDManagerClose(manager, 0) }
        device = nil; manager = nil; failures = 0
    }
}
