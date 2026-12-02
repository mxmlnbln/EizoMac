import Foundation
import CoreGraphics

/// Mirrors selected picture settings (contrast, color mode, …) between all connected EIZO monitors.
/// Changes made with the buttons on either monitor are detected by polling and copied to the others.
final class SettingsSync {
    struct Setting {
        let key: String
        let title: String
        let usages: [EizoUSBDisplay.Usage]
    }

    /// Order matters: the color mode comes first because switching it changes the per-mode values below.
    static let all: [Setting] = [
        Setting(key: "profile", title: "Farbmodus", usages: [.init(rawValue: 0xFF00_0015)]),
        Setting(key: "contrast", title: "Kontrast", usages: [.init(rawValue: 0x0082_0012)]),
        Setting(key: "colorTemp", title: "Farbtemperatur", usages: [.init(rawValue: 0xFF00_0007)]),
        Setting(key: "gamma", title: "Gamma", usages: [.init(rawValue: 0xFF00_0066)]),
        Setting(key: "saturation", title: "Sättigung", usages: [.init(rawValue: 0xFF00_00B3)]),
        Setting(key: "hue", title: "Farbton", usages: [.init(rawValue: 0xFF00_00B4)]),
        Setting(key: "gain", title: "Farbverstärkung (R/G/B)",
                usages: [.init(rawValue: 0x0082_0016), .init(rawValue: 0x0082_0018), .init(rawValue: 0x0082_001A)]),
        Setting(key: "overdrive", title: "Overdrive", usages: [.init(rawValue: 0xFF01_004A)]),
        Setting(key: "ecoOptimizer", title: "EcoView Optimizer 2", usages: [.init(rawValue: 0xFF01_00EB)]),
        Setting(key: "volume", title: "Lautstärke", usages: [.init(rawValue: 0x000C_00E0)]),
        Setting(key: "powerSave", title: "Energiesparmodus", usages: [.init(rawValue: 0xFF01_0054)]),
        Setting(key: "expansion", title: "Bildgröße", usages: [.init(rawValue: 0xFF00_00A5)]),
    ]
    /// Default: everything except per-panel calibration (gain) and the input-dependent picture size.
    static let defaultKeys = all.map(\.key).filter { $0 != "gain" && $0 != "expansion" }
    private static let profileUsage = EizoUSBDisplay.Usage(rawValue: 0xFF00_0015)

    private let defaults = UserDefaults.standard
    private let queue = DispatchQueue(label: "eizo.settingsSync")
    private var timer: Timer?
    private let monitors: () -> [EizoUSBDisplay]

    // Only touched on `queue`:
    private var lastKnown: [EizoUSBDisplay.Usage: Int] = [:]
    /// Value the reference had when copying it failed (e.g. setting locked in the target's color mode).
    private var failed: [EizoUSBDisplay.Usage: Int] = [:]

    init(monitors: @escaping () -> [EizoUSBDisplay]) {
        self.monitors = monitors
    }

    var enabledKeys: Set<String> {
        get { Set(defaults.stringArray(forKey: "syncSettings") ?? Self.defaultKeys) }
        set {
            defaults.set(Array(newValue).sorted(), forKey: "syncSettings")
            resetState()   // newly ticked settings are first copied from the reference monitor
        }
    }

    /// Serial of the monitor that wins when both differ. Defaults to the main display.
    var referenceSerial: String? {
        get { defaults.string(forKey: "syncReference") ?? Self.mainDisplaySerial }
        set { defaults.set(newValue, forKey: "syncReference"); resetState() }
    }

    static var mainDisplaySerial: String? {
        let s = CGDisplaySerialNumber(CGMainDisplayID())
        return s == 0 ? nil : String(s)
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.tick() }
    }

    func resetState() {
        queue.async { self.lastKnown = [:]; self.failed = [:] }
        tick()
    }

    func tick() {
        let displays = monitors()
        let keys = enabledKeys
        guard displays.count >= 2, !keys.isEmpty else { return }
        let ref = referenceSerial
        queue.async { self.sync(displays, keys: keys, reference: ref) }
    }

    private func sync(_ displays: [EizoUSBDisplay], keys: Set<String>, reference: String?) {
        let referenceDisplay = displays.first { $0.serial == reference } ?? displays[0]
        for setting in Self.all where keys.contains(setting.key) {
            for usage in setting.usages {
                let values = displays.map { $0.readValue(usage) }
                guard values.allSatisfy({ $0 != nil }) else { continue }
                let v = values.map { $0! }
                if Set(v).count == 1 { lastKnown[usage] = v[0]; failed[usage] = nil; continue }

                // Exactly one monitor changed since last time → it was adjusted by hand, copy it.
                // Otherwise (first run, several changed) the reference monitor wins.
                let changed = displays.indices.filter { lastKnown[usage] != nil && v[$0] != lastKnown[usage] }
                let source = changed.count == 1 ? changed[0] : displays.firstIndex { $0 === referenceDisplay }!
                let value = v[source]
                if failed[usage] == value { continue }

                var ok = true
                for i in displays.indices where i != source && v[i] != value {
                    ok = displays[i].writeValue(usage, value) && ok
                }
                lastKnown[usage] = value
                failed[usage] = ok ? nil : value
                if !ok { log.notice("\(setting.title, privacy: .public) konnte nicht übernommen werden (im aktuellen Farbmodus gesperrt?)") }

                // A new color mode brings its own contrast/gamma/…: read those again next round.
                if usage == Self.profileUsage { return }
            }
        }
    }
}
