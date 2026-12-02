import Foundation
import CoreLocation
import os

/// Holds the shared brightness for all monitors and drives manual + automatic mode.
final class BrightnessController: NSObject, CLLocationManagerDelegate {
    enum AutoSource: Equatable {
        case macSensor(lux: Double), monitorSensor(lux: Double), sun(elevation: Double), none
        var description: String {
            switch self {
            case .macSensor(let l): return String(format: "Mac-Sensor %.0f lx", l)
            case .monitorSensor(let l): return String(format: "Monitor-Sensor %.0f lx", l)
            case .sun(let e): return String(format: "Sonne %.0f°", e)
            case .none: return "keine Quelle"
            }
        }
        var isSun: Bool { if case .sun = self { return true } else { return false } }
    }

    private let defaults = UserDefaults.standard
    private let eizoWatcher = EizoUSBWatcher()
    private var ddcDisplays: [DDCDisplay] = []
    /// All monitors that are kept in sync: EIZOs over USB plus other monitors that answer DDC/CI.
    var displays: [BrightnessTarget] { eizoWatcher.displays + ddcDisplays }
    var eizoCount: Int { eizoWatcher.displays.count }
    var eizoDisplays: [EizoUSBDisplay] { eizoWatcher.displays }
    private let sensor = AmbientLightSensor()
    private let locationManager = CLLocationManager()
    private var autoTimer: Timer?
    private var smoothedLux: Double?
    /// Last automatic value (without user offset); used when the user adjusts brightness in auto mode.
    private var lastAutoBase: Int?
    private var locationRequested = false
    /// After wake: jump straight to the new value instead of gliding (until this date).
    private var snapUntil: Date?
    /// Screens are off: change nothing (the monitors can't be reached, and drifting would only have to be undone).
    private var asleep = false
    private var sensorSeen = false
    private var fastFade = false
    /// Smooth fade for automatic changes: output value (fractional %) moving towards `fadeTarget`.
    private var output: Double?
    private var fadeTarget: Double = 0
    private var fadeTimer: Timer?

    /// Called on the main thread whenever brightness/state changes (for menu + HUD).
    var onChange: (() -> Void)?
    /// Lightweight: only the brightness value changed (every step of a fade).
    var onValue: (() -> Void)?

    // MARK: Persistent settings

    private(set) var brightness: Int {
        get { defaults.object(forKey: "brightness") as? Int ?? 50 }
        set { defaults.set(newValue, forKey: "brightness") }
    }
    var autoMode: Bool {
        get { defaults.object(forKey: "autoMode") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoMode"); restartAutoTimer(); onChange?() }
    }
    /// User correction on top of the automatic value (set via keys/slider while in auto mode).
    /// With separate day/night brightness there is one per period.
    private(set) var autoOffset: Int {
        get { defaults.object(forKey: offsetKey) as? Int ?? defaults.integer(forKey: "autoOffset") }
        set { defaults.set(max(-100, min(100, newValue)), forKey: offsetKey) }
    }
    private var offsetKey: String { splitDayNight ? "autoOffset.\(isNight ? "night" : "day")" : "autoOffset" }

    // MARK: Day / night

    /// Tells whether it is "night" right now (Night Shift on). Set by the app delegate.
    var nightProvider: () -> Bool = { false }
    private(set) var isNight = false

    /// Optional: remember one brightness (manual) or correction (auto) for day and one for Night Shift.
    var splitDayNight: Bool {
        get { defaults.bool(forKey: "splitDayNight") }
        set {
            let offset = autoOffset
            if newValue {
                // Start both periods from what is set now, so switching the option on changes nothing.
                for p in ["day", "night"] {
                    defaults.set(brightness, forKey: "manualBrightness.\(p)")
                    defaults.set(offset, forKey: "autoOffset.\(p)")
                }
            }
            defaults.set(newValue, forKey: "splitDayNight")
            autoOffset = offset
            onChange?()
        }
    }

    /// Call when Night Shift may have changed: switches to the other period's brightness.
    func updatePeriod() {
        let night = nightProvider()
        guard night != isNight else { return }
        isNight = night
        guard splitDayNight else { return }
        log.notice("Wechsel zu \(night ? "Nacht" : "Tag", privacy: .public)")
        if autoMode {
            tickAuto(immediate: false)   // glides to the other period's correction
        } else if let v = defaults.object(forKey: "manualBrightness.\(night ? "night" : "day")") as? Int {
            apply(v, cause: "Tag/Nacht-Wechsel")
        }
        onChange?()
    }
    var minBrightness: Int {
        get { defaults.object(forKey: "minBrightness") as? Int ?? 5 }
        set { defaults.set(newValue, forKey: "minBrightness"); if autoMode { tickAuto(immediate: true) } }
    }
    var maxBrightness: Int {
        get { defaults.object(forKey: "maxBrightness") as? Int ?? 100 }
        set { defaults.set(newValue, forKey: "maxBrightness"); if autoMode { tickAuto(immediate: true) } }
    }
    private var latitude: Double { defaults.object(forKey: "latitude") as? Double ?? 51.16 }
    private var longitude: Double { defaults.object(forKey: "longitude") as? Double ?? 10.45 }
    var hasStoredLocation: Bool { defaults.object(forKey: "latitude") != nil }

    private(set) var lastSource: AutoSource = .none
    var hasSensor: Bool { sensor.isAvailable }

    // MARK: Lifecycle

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyReduced
    }

    func start() {
        isNight = nightProvider()
        eizoWatcher.onChange = { [weak self] in
            guard let self else { return }
            self.apply(self.brightness)
            if self.autoMode { self.tickAuto(immediate: false) }   // monitor (re)connected: snaps if just woke
            self.onChange?()
        }
        eizoWatcher.start()
        rediscover()
        restartAutoTimer()
        if autoMode {
            // The monitors' USB connections come up a moment later; don't dim to the sun estimate meanwhile.
            snapUntil = Date().addingTimeInterval(10)
            tickAuto(immediate: true)
        } else { apply(brightness) }
    }

    /// Re-scans DDC/CI monitors (EIZOs over USB are tracked automatically via hot-plug).
    /// Only monitors that actually answer DDC are used, so EIZOs without DDC/CI are not double-counted.
    func rediscover() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let responsive = DDC.externalDisplays().filter { $0.read(vcp: DDCDisplay.vcpBrightness) != nil }
            DispatchQueue.main.async {
                guard let self else { return }
                self.ddcDisplays = responsive
                self.apply(self.brightness)
                self.onChange?()
            }
        }
        apply(brightness)
        onChange?()
    }

    // MARK: Brightness

    private func apply(_ value: Int, cause: String = "") {
        stopFade()
        let v = max(0, min(100, value))
        if !cause.isEmpty && v != brightness { log.notice("Helligkeit \(self.brightness)% → \(v)% (\(cause, privacy: .public))") }
        brightness = v
        output = Double(v)
        for d in displays { d.setBrightness(v) }
    }

    /// Fades to `target` in the monitors' finest steps (½ %) at ~30 fps, easing out, so automatic
    /// changes look like one continuous movement instead of visible jumps.
    private func fade(to target: Int) {
        if fadeTimer == nil, Int(fadeTarget.rounded()) != target || output == nil {
            let from = Int((output ?? Double(brightness)).rounded())
            if from != target { log.notice("Überblenden \(from)% → \(target)% (\(self.lastSource.description, privacy: .public), Korrektur \(self.autoOffset))") }
        }
        fadeTarget = Double(max(0, min(100, target)))
        if output == nil { output = Double(brightness) }
        guard fadeTimer == nil, output != fadeTarget else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.fadeStep() }
        RunLoop.main.add(t, forMode: .common)   // keep fading while the menu is open
        fadeTimer = t
    }

    private func fadeStep() {
        guard var v = output else { stopFade(); return }
        let diff = fadeTarget - v
        // ~1.5 s time constant, but at least 3 %/s so small corrections don't crawl.
        let step = fastFade ? max(abs(diff) / 5, 0.5) : max(abs(diff) / 45, 0.1)
        v = abs(diff) <= step ? fadeTarget : v + (diff > 0 ? step : -step)
        output = v
        for d in displays { d.setBrightness(v) }
        let rounded = Int(v.rounded())
        let done = v == fadeTarget
        if done { stopFade(); fastFade = false; log.notice("Überblenden beendet bei \(rounded)%") }
        if rounded != brightness {
            brightness = rounded
            onValue?()
        }
        if done { onChange?() }
    }

    private func stopFade() {
        fastFade = false
        fadeTimer?.invalidate()
        fadeTimer = nil
    }

    /// Brightness keys: 16 steps like macOS. `fine` (⌥⇧) uses 1/4 steps.
    func step(up: Bool, fine: Bool = false) {
        let delta = (fine ? 100.0 / 64 : 100.0 / 16) * (up ? 1 : -1)
        let target = Int((Double(brightness) + delta).rounded())
        set(target)
    }

    /// Set an absolute value (slider/keys). In auto mode this becomes the user's offset.
    func set(_ value: Int) {
        let v = max(0, min(100, value))
        if autoMode, let base = lastAutoBase ?? autoBaseValue() { autoOffset = v - base }
        if splitDayNight && !autoMode { defaults.set(v, forKey: "manualBrightness.\(isNight ? "night" : "day")") }
        apply(v, cause: autoMode ? "Taste/Regler, Automatik-Korrektur \(autoOffset)" : "Taste/Regler")
        onChange?()
    }

    // MARK: Auto mode

    /// Mac or screens woke up: the light has usually changed a lot since, and the screen was dark anyway,
    /// so forget the old light reading and jump to the new value as soon as a sensor answers.
    func didSleep() {
        asleep = true
        stopFade()
        log.notice("Bildschirme aus: Automatik pausiert bei \(self.brightness)%")
    }

    func didWake() {
        asleep = false
        log.notice("Aufgewacht: Helligkeit \(self.brightness)%, Automatik \(self.autoMode ? "an" : "aus", privacy: .public)")
        smoothedLux = nil
        lastAutoBase = nil
        snapUntil = Date().addingTimeInterval(20)
        guard autoMode else { apply(brightness); return }
        tickAuto(immediate: false)
    }

    private func restartAutoTimer() {
        autoTimer?.invalidate()
        autoTimer = nil
        guard autoMode else { return }
        autoTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tickAuto(immediate: false) }
    }

    /// Automatic brightness without user offset (0…100), or nil if no source is available.
    private func autoBaseValue() -> Int? {
        let factor: Double
        let macLux = sensor.lux()
        let monitorLux = macLux == nil ? self.monitorLux() : nil
        if let lux = macLux ?? monitorLux {
            smoothedLux = smoothedLux.map { $0 * 0.7 + lux * 0.3 } ?? lux
            let l = smoothedLux!
            // Logarithmic perception: ~0 lux → min, ≥ 600 lux (bright room, EIZO's own "bright point") → max.
            factor = max(0, min(1, log10(l + 1) / log10(601)))
            lastSource = macLux != nil ? .macSensor(lux: l) : .monitorSensor(lux: l)
            sensorSeen = true
        } else {
            // Right after wake the monitors' USB may not be back yet: wait for their sensor instead of
            // jumping to the sun estimate.
            if let until = snapUntil, Date() < until, sensorSeen { return nil }
            if !hasStoredLocation && !locationRequested {
                locationRequested = true  // only ask for location if we really need the sun fallback
                locationManager.requestWhenInUseAuthorization()
                locationManager.requestLocation()
            }
            factor = SunSchedule.daylightFactor(latitude: latitude, longitude: longitude)
            lastSource = .sun(elevation: SunSchedule.elevation(latitude: latitude, longitude: longitude))
        }
        let lo = Double(min(minBrightness, maxBrightness)), hi = Double(max(minBrightness, maxBrightness))
        let base = Int((lo + factor * (hi - lo)).rounded())
        lastAutoBase = base
        return base
    }

    /// Average of the EIZO monitors' own ambient light sensors.
    private func monitorLux() -> Double? {
        let values = eizoWatcher.displays.compactMap { $0.readAmbientLight() }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    var hasMonitorSensor: Bool { eizoCount > 0 }

    /// Give the monitors back their own settings (Auto EcoView) – call on quit.
    func releaseMonitors() {
        eizoWatcher.displays.forEach { $0.releaseControl() }
    }

    private func tickAuto(immediate: Bool) {
        guard autoMode, !asleep, let base = autoBaseValue() else { return }
        let snap = immediate || snapUntil.map { Date() < $0 } == true
        snapUntil = nil
        let target = max(0, min(100, base + autoOffset))
        if snap && !immediate {
            // Right after wake: one quick fade (~0.4 s) to the right level instead of several slow steps.
            fastFade = true
            fade(to: target)
        } else if snap {
            if target != brightness || fadeTimer != nil { apply(target, cause: "\(lastSource.description), Korrektur \(autoOffset), sofort") }
            onChange?()
        } else if abs(target - brightness) > 1 || fadeTimer != nil {   // ignore ±1 % sensor jitter
            fade(to: target)
        } else {
            onChange?()
        }
    }

    func resetAutoOffset() {
        autoOffset = 0
        tickAuto(immediate: true)
    }

    // MARK: CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        defaults.set(loc.coordinate.latitude, forKey: "latitude")
        defaults.set(loc.coordinate.longitude, forKey: "longitude")
        if autoMode { tickAuto(immediate: false) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .notDetermined, .denied, .restricted: break
        default: manager.requestLocation()
        }
    }
}
