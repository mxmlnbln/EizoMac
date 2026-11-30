import AppKit

/// Night Shift control via the private CoreBrightness framework (CBBlueLightClient), like Shifty.
final class NightShift {
    struct Status {
        var available: Bool       // Night Shift supported/usable (first BOOL, always 1 in practice)
        var enabled: Bool         // currently tinting – this is the on/off state the user sees
        var mode: Int32           // 0 = off/manual, 1 = sunset → sunrise, 2 = custom
        var from: (hour: Int32, minute: Int32)
        var to: (hour: Int32, minute: Int32)
    }

    private typealias GetStatusFn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
    private typealias SetBoolFn = @convention(c) (AnyObject, Selector, Bool) -> Bool
    private typealias GetFloatFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Float>) -> Bool
    private typealias SetStrengthFn = @convention(c) (AnyObject, Selector, Float, Bool) -> Bool
    private typealias SetBlockFn = @convention(c) (AnyObject, Selector, @escaping @convention(block) () -> Void) -> Void

    private let client: NSObject

    init?() {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        guard let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type else { return nil }
        client = cls.init()
        guard client.responds(to: NSSelectorFromString("getBlueLightStatus:")) else { return nil }
    }

    private func fn<T>(_ name: String, _ type: T.Type) -> (T, Selector) {
        let sel = NSSelectorFromString(name)
        return (unsafeBitCast(client.method(for: sel), to: type), sel)
    }

    func status() -> Status? {
        // Layout: BOOL active, enabled, sunSchedulePermitted; int mode; {int h, m} from, to; uint64 flags; BOOL available
        var buf = [UInt8](repeating: 0, count: 64)
        let (f, sel) = fn("getBlueLightStatus:", GetStatusFn.self)
        guard buf.withUnsafeMutableBytes({ f(client, sel, $0.baseAddress!) }) else { return nil }
        func int(_ o: Int) -> Int32 { buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: Int32.self) } }
        return Status(available: buf[0] != 0, enabled: buf[1] != 0, mode: int(4),
                      from: (int(8), int(12)), to: (int(16), int(20)))
    }

    var isActive: Bool { status()?.enabled ?? false }

    func setActive(_ on: Bool) {
        let (f, sel) = fn("setEnabled:", SetBoolFn.self)
        _ = f(client, sel, on)
    }

    /// 0…1 (cooler … warmer)
    var strength: Float {
        get {
            var v: Float = 0
            let (f, sel) = fn("getStrength:", GetFloatFn.self)
            return f(client, sel, &v) ? v : 0.5
        }
        set {
            let (f, sel) = fn("setStrength:commit:", SetStrengthFn.self)
            _ = f(client, sel, max(0, min(1, newValue)), true)
        }
    }

    /// Called (on the main thread) whenever Night Shift changes, also when changed elsewhere.
    func observe(_ handler: @escaping () -> Void) {
        let (f, sel) = fn("setStatusNotificationBlock:", SetBlockFn.self)
        f(client, sel, { DispatchQueue.main.async(execute: handler) })
    }

    /// Whether the macOS schedule would have Night Shift on right now.
    func scheduleWantsActive(latitude: Double, longitude: Double, date: Date = Date()) -> Bool {
        guard let s = status() else { return false }
        switch s.mode {
        case 1:
            return SunSchedule.elevation(date: date, latitude: latitude, longitude: longitude) < -0.833
        case 2:
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            let now = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            let from = Int(s.from.hour) * 60 + Int(s.from.minute), to = Int(s.to.hour) * 60 + Int(s.to.minute)
            return from <= to ? (now >= from && now < to) : (now >= from || now < to)
        default:
            return false
        }
    }

    var scheduleDescription: String {
        guard let s = status() else { return "" }
        switch s.mode {
        case 1: return "Zeitplan: Sonnenuntergang bis -aufgang"
        case 2: return String(format: "Zeitplan: %02d:%02d – %02d:%02d", s.from.hour, s.from.minute, s.to.hour, s.to.minute)
        default: return "Kein Zeitplan"
        }
    }
}

/// System dark mode (private SkyLight call, falls back to AppleScript/System Events).
enum DarkMode {
    private typealias SetFn = @convention(c) (Bool) -> Void
    private static let setLegacy: SetFn? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
              let sym = dlsym(h, "SLSSetAppearanceThemeLegacy") else { return nil }
        return unsafeBitCast(sym, to: SetFn.self)
    }()

    static var isOn: Bool {
        UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String == "Dark"
    }

    static func set(_ on: Bool) {
        guard on != isOn else { return }
        if let setLegacy { setLegacy(on); return }
        let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)"
        NSAppleScript(source: script)?.executeAndReturnError(nil)
    }
}

/// Shifty's features on top of Night Shift: pause for a while, pause for certain apps, dark mode sync.
final class NightShiftController {
    let nightShift: NightShift
    private let defaults = UserDefaults.standard
    var onChange: (() -> Void)?

    private var pauseTimer: Timer?
    private(set) var pausedUntil: Date?
    /// Set when *we* switched Night Shift off because of an excluded app.
    private var pausedForApp = false
    private var lastActive: Bool

    /// "Night" for brightness purposes: Night Shift is on, or only temporarily paused by us.
    var isNightPeriod: Bool { nightShift.isActive || pausedForApp || pausedUntil != nil }

    var excludedApps: Set<String> {
        get { Set(defaults.stringArray(forKey: "nightShiftExcludedApps") ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: "nightShiftExcludedApps") }
    }
    var darkModeSync: Bool {
        get { defaults.object(forKey: "nightShiftDarkModeSync") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "nightShiftDarkModeSync"); if newValue { DarkMode.set(nightShift.isActive) } }
    }
    var clickToggles: Bool {
        get { defaults.object(forKey: "nightShiftClickToggles") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "nightShiftClickToggles") }
    }

    private var latitude: Double { defaults.object(forKey: "latitude") as? Double ?? 51.16 }
    private var longitude: Double { defaults.object(forKey: "longitude") as? Double ?? 10.45 }

    init?() {
        guard let ns = NightShift() else { return nil }
        nightShift = ns
        lastActive = ns.isActive
        migrateShiftySettings()
    }

    /// First launch: take over the user's Shifty preferences so switching apps changes nothing.
    private func migrateShiftySettings() {
        guard !defaults.bool(forKey: "migratedShifty"),
              let shifty = defaults.persistentDomain(forName: "io.natethompson.Shifty") else { return }
        defaults.set(true, forKey: "migratedShifty")
        if let v = shifty["isDarkModeSyncEnabled"] as? Bool { defaults.set(v, forKey: "nightShiftDarkModeSync") }
        if let v = shifty["isStatusToggleEnabled"] as? Bool { defaults.set(v, forKey: "nightShiftClickToggles") }
        if let apps = shifty["disabledApps"] as? [String] { excludedApps = Set(apps) }
    }

    func start() {
        nightShift.observe { [weak self] in self?.statusChanged() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.frontAppChanged(app?.bundleIdentifier)
        }
        if darkModeSync { DarkMode.set(nightShift.isActive) }
    }

    private func statusChanged() {
        let active = nightShift.isActive
        if active != lastActive {
            lastActive = active
            // Only follow "real" changes, not our temporary per-app pauses.
            if darkModeSync && !pausedForApp && pausedUntil == nil { DarkMode.set(active) }
        }
        onChange?()
    }

    // MARK: Toggle / pause

    func toggle() {
        cancelPause()
        nightShift.setActive(!nightShift.isActive)
    }

    func pause(for interval: TimeInterval) {
        cancelPause()
        nightShift.setActive(false)
        pausedUntil = Date().addingTimeInterval(interval)
        pauseTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.pausedUntil = nil
            if self.nightShift.scheduleWantsActive(latitude: self.latitude, longitude: self.longitude) {
                self.nightShift.setActive(true)
            }
            self.onChange?()
        }
        onChange?()
    }

    func cancelPause() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        pausedUntil = nil
    }

    // MARK: Per-app exclusion

    func toggleExclusion(for bundleID: String) {
        var set = excludedApps
        if set.contains(bundleID) { set.remove(bundleID) } else { set.insert(bundleID) }
        excludedApps = set
        frontAppChanged(bundleID)
    }

    private func frontAppChanged(_ bundleID: String?) {
        let excluded = bundleID.map(excludedApps.contains) ?? false
        if excluded, nightShift.isActive {
            pausedForApp = true
            nightShift.setActive(false)
        } else if !excluded, pausedForApp {
            pausedForApp = false
            let manual = nightShift.status()?.mode == 0
            if pausedUntil == nil && (manual || nightShift.scheduleWantsActive(latitude: latitude, longitude: longitude)) {
                nightShift.setActive(true)
            }
        }
    }
}
