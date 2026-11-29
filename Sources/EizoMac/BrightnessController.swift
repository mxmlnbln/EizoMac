import Foundation
import CoreLocation

/// Holds the shared brightness for all monitors and drives manual + automatic mode.
final class BrightnessController: NSObject, CLLocationManagerDelegate {
    enum AutoSource: Equatable { case sensor(lux: Double), sun(elevation: Double), none }

    private let defaults = UserDefaults.standard
    private(set) var displays: [DDCDisplay] = []
    private let sensor = AmbientLightSensor()
    private let locationManager = CLLocationManager()
    private var autoTimer: Timer?
    private var smoothedLux: Double?

    /// Called on the main thread whenever brightness/state changes (for menu + HUD).
    var onChange: (() -> Void)?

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
    private(set) var autoOffset: Int {
        get { defaults.integer(forKey: "autoOffset") }
        set { defaults.set(max(-100, min(100, newValue)), forKey: "autoOffset") }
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
        rediscover()
        if !hasSensor { locationManager.requestWhenInUseAuthorization(); locationManager.requestLocation() }
        restartAutoTimer()
        if autoMode { tickAuto(immediate: true) } else { apply(brightness) }
    }

    func rediscover() {
        displays = DDC.externalDisplays()
        apply(brightness)
        onChange?()
    }

    // MARK: Brightness

    private func apply(_ value: Int) {
        let v = max(0, min(100, value))
        brightness = v
        for d in displays { d.setBrightness(v) }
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
        if autoMode, let base = autoBaseValue() { autoOffset = v - base }
        apply(v)
        onChange?()
    }

    // MARK: Auto mode

    private func restartAutoTimer() {
        autoTimer?.invalidate()
        autoTimer = nil
        guard autoMode else { return }
        autoTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tickAuto(immediate: false) }
    }

    /// Automatic brightness without user offset (0…100), or nil if no source is available.
    private func autoBaseValue() -> Int? {
        let factor: Double
        if let lux = sensor.lux() {
            smoothedLux = smoothedLux.map { $0 * 0.7 + lux * 0.3 } ?? lux
            let l = smoothedLux!
            // Logarithmic perception: ~0 lux → min, ~1000 lux (bright room/daylight) → max.
            factor = max(0, min(1, log10(l + 1) / 3))
            lastSource = .sensor(lux: l)
        } else {
            factor = SunSchedule.daylightFactor(latitude: latitude, longitude: longitude)
            lastSource = .sun(elevation: SunSchedule.elevation(latitude: latitude, longitude: longitude))
        }
        let lo = Double(min(minBrightness, maxBrightness)), hi = Double(max(minBrightness, maxBrightness))
        return Int((lo + factor * (hi - lo)).rounded())
    }

    private func tickAuto(immediate: Bool) {
        guard autoMode, let base = autoBaseValue() else { return }
        let target = max(0, min(100, base + autoOffset))
        let diff = target - brightness
        guard diff != 0 else { onChange?(); return }
        // Glide slowly towards the target so changes are not noticeable.
        let stepSize = immediate ? abs(diff) : max(1, abs(diff) / 4)
        apply(brightness + (diff > 0 ? stepSize : -stepSize))
        onChange?()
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
