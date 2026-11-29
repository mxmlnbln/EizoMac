import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = BrightnessController()
    private let hud = BrightnessHUD()
    private lazy var keyTap = MediaKeyTap { [weak self] up, fine in
        guard let self else { return }
        self.controller.step(up: up, fine: fine)
        self.hud.show(value: self.controller.brightness, auto: self.controller.autoMode)
    }

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let slider = NSSlider(value: 50, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let valueLabel = NSTextField(labelWithString: "")
    private let autoItem = NSMenuItem(title: "Automatisch anpassen", action: #selector(toggleAuto), keyEquivalent: "")
    private let sourceItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let offsetItem = NSMenuItem(title: "Manuelle Korrektur zurücksetzen", action: #selector(resetOffset), keyEquivalent: "")
    private let displaysItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let hintItem = NSMenuItem(title: "    Weiterer EIZO? USB-Kabel (USB-B) zum Mac anschließen", action: nil, keyEquivalent: "")
    private let accessItem = NSMenuItem(title: "⚠︎ Bedienungshilfen-Zugriff erteilen…", action: #selector(grantAccess), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Beim Anmelden starten", action: #selector(toggleLogin), keyEquivalent: "")
    private var accessTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: "Monitorhelligkeit")
        buildMenu()
        statusItem.menu = menu

        controller.onChange = { [weak self] in self?.refresh() }
        controller.start()
        setupKeyTap()
        observeSystem()
        refresh()
    }

    // MARK: Menu

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        let sliderView = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 34))
        let icon = NSImageView(frame: NSRect(x: 16, y: 8, width: 18, height: 18))
        icon.image = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: nil)
        slider.frame = NSRect(x: 40, y: 6, width: 170, height: 22)
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.isContinuous = true
        valueLabel.frame = NSRect(x: 214, y: 9, width: 40, height: 16)
        valueLabel.alignment = .right
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        [icon, slider, valueLabel].forEach(sliderView.addSubview)
        let sliderItem = NSMenuItem()
        sliderItem.view = sliderView
        menu.addItem(sliderItem)
        menu.addItem(.separator())

        autoItem.target = self
        menu.addItem(autoItem)
        sourceItem.isEnabled = false
        menu.addItem(sourceItem)
        offsetItem.target = self
        menu.addItem(offsetItem)

        let rangeMenu = NSMenu()
        let minMenu = NSMenu(), maxMenu = NSMenu()
        for v in [0, 5, 10, 15, 20, 30, 40] {
            let i = NSMenuItem(title: "\(v) %", action: #selector(setMin(_:)), keyEquivalent: ""); i.tag = v; i.target = self
            minMenu.addItem(i)
        }
        for v in [50, 60, 70, 80, 90, 100] {
            let i = NSMenuItem(title: "\(v) %", action: #selector(setMax(_:)), keyEquivalent: ""); i.tag = v; i.target = self
            maxMenu.addItem(i)
        }
        let minItem = NSMenuItem(title: "Minimum (dunkel)", action: nil, keyEquivalent: ""); minItem.submenu = minMenu
        let maxItem = NSMenuItem(title: "Maximum (hell)", action: nil, keyEquivalent: ""); maxItem.submenu = maxMenu
        rangeMenu.addItem(minItem); rangeMenu.addItem(maxItem)
        let rangeItem = NSMenuItem(title: "Automatik-Bereich", action: nil, keyEquivalent: "")
        rangeItem.submenu = rangeMenu
        menu.addItem(rangeItem)
        menu.addItem(.separator())

        displaysItem.isEnabled = false
        menu.addItem(displaysItem)
        hintItem.isEnabled = false
        menu.addItem(hintItem)
        let rescan = NSMenuItem(title: "Monitore neu suchen", action: #selector(rescan), keyEquivalent: "r")
        rescan.target = self
        menu.addItem(rescan)
        accessItem.target = self
        menu.addItem(accessItem)
        menu.addItem(.separator())
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(NSMenuItem(title: "Beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.releaseMonitors()
    }

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    private func refresh() {
        slider.integerValue = controller.brightness
        valueLabel.stringValue = "\(controller.brightness) %"
        autoItem.state = controller.autoMode ? .on : .off
        switch controller.lastSource {
        case .macSensor(let lux): sourceItem.title = String(format: "    Lichtsensor (Mac): %.0f lx", lux)
        case .monitorSensor(let lux): sourceItem.title = String(format: "    Lichtsensor (Monitor): %.0f lx", lux)
        case .sun(let e): sourceItem.title = String(format: "    Kein Sensor – Sonnenstand: %.0f°%@", e,
                                                    controller.hasStoredLocation ? "" : " (Standort geschätzt)")
        case .none: sourceItem.title = "    –"
        }
        sourceItem.isHidden = !controller.autoMode
        offsetItem.isHidden = !controller.autoMode
        let n = controller.displays.count
        displaysItem.title = n == 0 ? "Keine steuerbaren Monitore gefunden" : "\(n) Monitor\(n == 1 ? "" : "e") synchronisiert"
        displaysItem.toolTip = controller.displays.map(\.name).joined(separator: "\n")
        hintItem.isHidden = !(controller.eizoCount > 0 && NSScreen.screens.count > n) // a screen without control
        accessItem.isHidden = MediaKeyTap.isTrusted && keyTap.isRunning
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        if let menu = rangeMenuItems() {
            menu.min.forEach { $0.state = $0.tag == controller.minBrightness ? .on : .off }
            menu.max.forEach { $0.state = $0.tag == controller.maxBrightness ? .on : .off }
        }
    }

    private func rangeMenuItems() -> (min: [NSMenuItem], max: [NSMenuItem])? {
        guard let range = menu.items.first(where: { $0.title == "Automatik-Bereich" })?.submenu,
              let minM = range.items.first?.submenu, let maxM = range.items.last?.submenu else { return nil }
        return (minM.items, maxM.items)
    }

    // MARK: Actions

    @objc private func sliderChanged() {
        controller.set(slider.integerValue)
        valueLabel.stringValue = "\(controller.brightness) %"
    }
    @objc private func toggleAuto() { controller.autoMode.toggle() }
    @objc private func resetOffset() { controller.resetAutoOffset() }
    @objc private func setMin(_ sender: NSMenuItem) { controller.minBrightness = sender.tag; refresh() }
    @objc private func setMax(_ sender: NSMenuItem) { controller.maxBrightness = sender.tag; refresh() }
    @objc private func rescan() { controller.rediscover() }

    @objc private func grantAccess() {
        MediaKeyTap.promptForAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            NSAlert(error: error).runModal()
        }
        refresh()
    }

    // MARK: System integration

    private func setupKeyTap() {
        if MediaKeyTap.isTrusted, keyTap.start() { return }
        MediaKeyTap.promptForAccess()
        // Poll until the user grants access, then install the tap without requiring a restart.
        accessTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            guard let self, MediaKeyTap.isTrusted, self.keyTap.start() else { return }
            t.invalidate()
            self.refresh()
        }
    }

    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.controller.rediscover() }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.controller.rediscover() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.controller.rediscover() }
        }
    }
}
