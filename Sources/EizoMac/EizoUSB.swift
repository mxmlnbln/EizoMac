import Foundation
import IOKit.hid
import os

/// Anything whose brightness we can set (EIZO via USB, other monitors via DDC/CI).
protocol BrightnessTarget: AnyObject {
    var name: String { get }
    /// 0…100 %, fractions allowed for smooth fades. Must be cheap to call often; implementations coalesce.
    func setBrightness(_ percent: Double)
}

extension BrightnessTarget {
    func setBrightness(_ percent: Int) { setBrightness(Double(percent)) }
}

/// Coalesces rapid brightness changes on a serial queue: only the newest value is sent.
final class CoalescingWriter {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: Int?
    private var running = false
    private let send: (Int) -> Void

    init(queue: DispatchQueue, send: @escaping (Int) -> Void) {
        self.queue = queue
        self.send = send
    }

    func submit(_ value: Int) {
        lock.lock()
        pending = value
        let start = !running
        running = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let v = pending else { running = false; lock.unlock(); return }
            pending = nil
            lock.unlock()
            send(v)
        }
    }
}

/// EIZO FlexScan monitors controlled through their proprietary USB HID interface
/// (what EIZO's Screen InStyle uses). Protocol per github.com/markbolhuis/libeizo.
/// Needs the monitor's USB upstream port connected to the Mac (USB-C cable, or USB-B cable for HDMI/DP).
final class EizoUSBDisplay: BrightnessTarget {
    static let vendorID = 0x056D
    private static let maxRawBrightness = 200

    /// Usages as named in libeizo (page in the high 16 bits).
    struct Usage: Hashable {
        let rawValue: UInt32
        static let brightness = Usage(rawValue: 0x0082_0010)     // VESA monitor page, 0…200
        static let autoEcoView = Usage(rawValue: 0xFF00_00B9)    // monitor's own automatic brightness, 0/1
        static let ecoViewSensor = Usage(rawValue: 0xFF01_000C)  // monitor's ambient light sensor (lux)
    }

    private enum Report: Int {
        case set = 0x02, get = 0x03, counter = 0x06, verify = 0x07, serialModel = 0x08
    }

    let device: IOHIDDevice
    let serial: String
    let model: String
    var name: String { "\(model) (\(serial))" }
    /// All HID traffic for this monitor runs here, so request/verify pairs never interleave.
    private let io: DispatchQueue
    /// Takes raw values (0…200, i.e. half-percent steps) so fades are as fine as the monitor allows.
    private lazy var writer = CoalescingWriter(queue: io) { [weak self] raw in
        guard let self else { return }
        if !self.set(.brightness, raw) { log.error("Helligkeit für \(self.name, privacy: .public) konnte nicht gesetzt werden") }
    }
    private var lastRaw: Int?

    init?(device: IOHIDDevice) {
        self.device = device
        guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return nil }
        guard let sm = Self.getReport(device, .serialModel, length: 25), sm.count >= 25 else { return nil }
        serial = Self.ascii(sm[1..<9])
        model = Self.ascii(sm[9..<25])
        io = DispatchQueue(label: "eizo.\(serial)")
    }

    // MARK: Public API

    func setBrightness(_ percent: Double) {
        let raw = Int((max(0, min(100, percent)) * Double(Self.maxRawBrightness) / 100).rounded())
        guard raw != lastRaw else { return }   // fades call this often; only send real changes
        lastRaw = raw
        writer.submit(raw)
    }

    func readBrightness() -> Int? {
        io.sync { get(.brightness) }.map { Int((Double($0) * 100 / Double(Self.maxRawBrightness)).rounded()) }
    }

    /// Ambient light measured by the monitor's EcoView sensor (lux).
    func readAmbientLight() -> Double? {
        io.sync { get(.ecoViewSensor) }.map(Double.init)
    }

    /// Auto EcoView makes the monitor ignore brightness from outside, so we switch it off while we are in
    /// charge and remember the user's original setting to restore it on quit.
    func takeControl() {
        io.async { [self] in
            guard let eco = get(.autoEcoView), eco != 0 else { return }
            UserDefaults.standard.set(eco, forKey: "autoEcoViewOriginal.\(serial)")
            if set(.autoEcoView, 0) { log.notice("Auto EcoView an \(self.name, privacy: .public) ausgeschaltet") }
        }
    }

    /// Generic access to any 16-bit setting (used for syncing picture settings between monitors).
    func readValue(_ usage: Usage) -> Int? { io.sync { get(usage) } }
    @discardableResult
    func writeValue(_ usage: Usage, _ value: Int) -> Bool { io.sync { set(usage, value) } }

    func releaseControl() {
        let key = "autoEcoViewOriginal.\(serial)"
        guard let original = UserDefaults.standard.object(forKey: key) as? Int else { return }
        io.sync { if set(.autoEcoView, original) { UserDefaults.standard.removeObject(forKey: key) } }
    }

    // MARK: Protocol (call on `io` only)

    private func get(_ usage: Usage) -> Int? {
        for _ in 0..<2 {
            guard let counter = counter(),
                  Self.setReport(device, .get, payload: Self.frame(.get, usage: usage, counter: counter, value: nil)),
                  let reply = Self.getReport(device, .get, length: 39), reply.count >= 9,
                  verify(usage, counter: counter) else { usleep(20_000); continue }
            return Int(reply[7]) | Int(reply[8]) << 8
        }
        return nil
    }

    @discardableResult
    private func set(_ usage: Usage, _ value: Int) -> Bool {
        for _ in 0..<2 {
            guard let counter = counter() else { continue }
            if Self.setReport(device, .set, payload: Self.frame(.set, usage: usage, counter: counter, value: UInt16(value))),
               verify(usage, counter: counter) { return true }
            usleep(20_000)
        }
        return false
    }

    private func counter() -> UInt16? {
        guard let r = Self.getReport(device, .counter, length: 3), r.count >= 3 else { return nil }
        return UInt16(r[1]) | UInt16(r[2]) << 8
    }

    private func verify(_ usage: Usage, counter: UInt16) -> Bool {
        guard let r = Self.getReport(device, .verify, length: 8), r.count >= 8 else { return false }
        let echoed = Array(r[1..<5])
        let echoedCounter = UInt16(r[5]) | UInt16(r[6]) << 8
        return echoed == Self.usageBytes(usage) && echoedCounter == counter && r[7] == 0
    }

    /// Wire format: [reportID][usage, 16-bit halves swapped, LE32][counter LE16][value LE16][zero padding] = 39 bytes.
    private static func usageBytes(_ usage: Usage) -> [UInt8] {
        let u = usage.rawValue
        let swapped = (u << 16) | (u >> 16)
        return withUnsafeBytes(of: swapped.littleEndian) { Array($0) }
    }

    private static func frame(_ report: Report, usage: Usage, counter: UInt16, value: UInt16?) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 39)
        b[0] = UInt8(report.rawValue)
        b.replaceSubrange(1..<5, with: usageBytes(usage))
        withUnsafeBytes(of: counter.littleEndian) { b.replaceSubrange(5..<7, with: $0) }
        if let value { withUnsafeBytes(of: value.littleEndian) { b.replaceSubrange(7..<9, with: $0) } }
        return b
    }

    private static func getReport(_ device: IOHIDDevice, _ report: Report, length: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: length)
        buf[0] = UInt8(report.rawValue)
        var len = CFIndex(length)
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, report.rawValue, &buf, &len) == kIOReturnSuccess else { return nil }
        return Array(buf.prefix(len))
    }

    private static func setReport(_ device: IOHIDDevice, _ report: Report, payload: [UInt8]) -> Bool {
        var b = payload
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, report.rawValue, &b, b.count) == kIOReturnSuccess
    }

    private static func ascii(_ bytes: ArraySlice<UInt8>) -> String {
        String(bytes: bytes.filter { $0 >= 0x20 && $0 < 0x7F }, encoding: .ascii)?
            .trimmingCharacters(in: .whitespaces) ?? "?"
    }
}

/// Watches for EIZO monitors being plugged in / removed over USB.
final class EizoUSBWatcher {
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private(set) var displays: [EizoUSBDisplay] = []
    var onChange: (() -> Void)?

    func start() {
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: EizoUSBDisplay.vendorID] as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            let me = Unmanaged<EizoUSBWatcher>.fromOpaque(ctx!).takeUnretainedValue()
            guard !me.displays.contains(where: { $0.device == device }) else { return }
            guard let d = EizoUSBDisplay(device: device) else {
                log.error("EIZO-USB-Gerät gefunden, aber nicht ansprechbar")
                return
            }
            log.notice("\(d.name, privacy: .public) über USB verbunden")
            d.takeControl()
            me.displays.append(d)
            me.onChange?()
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            let me = Unmanaged<EizoUSBWatcher>.fromOpaque(ctx!).takeUnretainedValue()
            me.displays.removeAll { $0.device == device }
            log.notice("EIZO-USB-Gerät getrennt, \(me.displays.count) verbleiben")
            me.onChange?()
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private static var probeManager: IOHIDManager?  // must outlive the devices it returned

    /// Synchronous snapshot (used by the --probe command line mode).
    static func currentDisplays() -> [EizoUSBDisplay] {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        probeManager = m
        IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: EizoUSBDisplay.vendorID] as CFDictionary)
        IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        let devices = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>) ?? []
        return devices.compactMap(EizoUSBDisplay.init(device:))
    }
}
