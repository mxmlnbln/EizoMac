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
    private let splitItem = NSMenuItem(title: "Getrennte Helligkeit für Tag und Nacht", action: #selector(toggleSplit), keyEquivalent: "")
    private let periodItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let displaysItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let hintItem = NSMenuItem(title: "    Weiterer EIZO? USB-Kabel (USB-B) zum Mac anschließen", action: nil, keyEquivalent: "")
    private let accessItem = NSMenuItem(title: "⚠︎ Bedienungshilfen-Zugriff erteilen…", action: #selector(grantAccess), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Beim Anmelden starten", action: #selector(toggleLogin), keyEquivalent: "")
    private var accessTimer: Timer?

    // Night Shift (replaces Shifty)
    private let nightShift = NightShiftController()
    private let nsItem = NSMenuItem(title: "Night Shift", action: #selector(toggleNightShift), keyEquivalent: "")
    private let nsSlider = NSSlider(value: 50, minValue: 0, maxValue: 100, target: nil, action: nil)
    private var nsSliderItem = NSMenuItem()
    private let nsScheduleItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let nsPauseItem = NSMenuItem(title: "", action: #selector(pauseNightShift), keyEquivalent: "")
    private let nsAppItem = NSMenuItem(title: "", action: #selector(toggleAppExclusion), keyEquivalent: "")
    private let nsDarkItem = NSMenuItem(title: "Dunkelmodus folgt Night Shift", action: #selector(toggleDarkSync), keyEquivalent: "")
    private let nsClickItem = NSMenuItem(title: "Klick aufs Symbol schaltet Night Shift (Menü: Rechtsklick)",
                                         action: #selector(toggleClickMode), keyEquivalent: "")
    private var menuFrontApp: NSRunningApplication?

    // Picture settings sync between the EIZOs
    private lazy var settingsSync = SettingsSync { [weak self] in self?.controller.eizoDisplays ?? [] }
    private let syncMenu = NSMenu()
    private let syncItem = NSMenuItem(title: "Monitor-Einstellungen abgleichen", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        buildMenu()
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        applyClickMode()

        nightShift?.onChange = { [weak self] in self?.controller.updatePeriod(); self?.refresh() }
        nightShift?.start()

        controller.nightProvider = { [weak self] in self?.nightShift?.isNightPeriod ?? false }
        controller.onChange = { [weak self] in self?.refresh() }
        controller.onValue = { [weak self] in
            guard let self else { return }
            self.slider.integerValue = self.controller.brightness
            self.valueLabel.stringValue = "\(self.controller.brightness) %"
        }
        controller.start()
        settingsSync.start()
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
        if nightShift != nil {
            splitItem.target = self
            splitItem.toolTip = "Merkt sich eine Helligkeit (bzw. Korrektur in der Automatik) für den Tag und eine für Night Shift"
            menu.addItem(splitItem)
            periodItem.isEnabled = false
            menu.addItem(periodItem)
        }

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

        if nightShift != nil {
            nsItem.target = self
            menu.addItem(nsItem)
            nsSliderItem = sliderMenuItem(nsSlider, symbol: "thermometer.medium", action: #selector(nsSliderChanged))
            menu.addItem(nsSliderItem)
            nsScheduleItem.isEnabled = false
            menu.addItem(nsScheduleItem)
            nsPauseItem.target = self
            menu.addItem(nsPauseItem)
            nsAppItem.target = self
            menu.addItem(nsAppItem)
            let options = NSMenu()
            nsDarkItem.target = self
            nsClickItem.target = self
            options.addItem(nsDarkItem)
            options.addItem(nsClickItem)
            let excluded = NSMenuItem(title: "Ausgenommene Apps", action: nil, keyEquivalent: "")
            excluded.submenu = NSMenu()
            options.addItem(.separator())
            options.addItem(excluded)
            let optionsItem = NSMenuItem(title: "Night-Shift-Optionen", action: nil, keyEquivalent: "")
            optionsItem.submenu = options
            menu.addItem(optionsItem)
            menu.addItem(.separator())
        }

        displaysItem.isEnabled = false
        menu.addItem(displaysItem)
        syncItem.submenu = syncMenu
        menu.addItem(syncItem)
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

    func menuWillOpen(_ menu: NSMenu) {
        // Status bar menus don't activate us, so this is the app the user is working in.
        menuFrontApp = NSWorkspace.shared.frontmostApplication
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        refresh()
        rebuildSyncMenu()
    }

    private func sliderMenuItem(_ slider: NSSlider, symbol: String, action: Selector) -> NSMenuItem {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 30))
        let icon = NSImageView(frame: NSRect(x: 16, y: 6, width: 18, height: 18))
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        slider.frame = NSRect(x: 40, y: 4, width: 206, height: 22)
        slider.target = self
        slider.action = action
        slider.isContinuous = true
        view.addSubview(icon)
        view.addSubview(slider)
        let item = NSMenuItem()
        item.view = view
        return item
    }

    private func rebuildSyncMenu() {
        syncMenu.removeAllItems()
        let monitors = controller.eizoDisplays
        guard monitors.count >= 2 else {
            syncMenu.addItem(NSMenuItem(title: "Erst ab zwei per USB verbundenen EIZOs", action: nil, keyEquivalent: ""))
            return
        }
        let enabled = settingsSync.enabledKeys
        for (title, sel) in [("Alle", #selector(syncAll)), ("Keine", #selector(syncNone))] {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            item.target = self
            syncMenu.addItem(item)
        }
        syncMenu.addItem(.separator())
        for setting in SettingsSync.all {
            let item = NSMenuItem(title: setting.title, action: #selector(toggleSyncSetting(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = setting.key
            item.state = enabled.contains(setting.key) ? .on : .off
            syncMenu.addItem(item)
        }
        syncMenu.addItem(.separator())
        let header = NSMenuItem(title: "Vorlage bei Unterschieden:", action: nil, keyEquivalent: "")
        header.isEnabled = false
        syncMenu.addItem(header)
        let main = SettingsSync.mainDisplaySerial
        for m in monitors.sorted(by: { ($0.serial == main ? 0 : 1, $0.serial) < ($1.serial == main ? 0 : 1, $1.serial) }) {
            let title = "\(m.name)" + (m.serial == main ? " – Hauptbildschirm" : "")
            let item = NSMenuItem(title: title, action: #selector(setSyncReference(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m.serial
            item.state = settingsSync.referenceSerial == m.serial ? .on : .off
            item.indentationLevel = 1
            syncMenu.addItem(item)
        }
        let hint = NSMenuItem(title: "Änderungen am Monitor-Menü werden auf den anderen übertragen", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        syncMenu.addItem(hint)
    }

    @objc private func syncAll() { settingsSync.enabledKeys = Set(SettingsSync.all.map(\.key)); rebuildSyncMenu() }
    @objc private func syncNone() { settingsSync.enabledKeys = []; rebuildSyncMenu() }
    @objc private func toggleSyncSetting(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        var keys = settingsSync.enabledKeys
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
        settingsSync.enabledKeys = keys
        rebuildSyncMenu()
    }
    @objc private func setSyncReference(_ sender: NSMenuItem) {
        settingsSync.referenceSerial = sender.representedObject as? String
        rebuildSyncMenu()
    }

    private func refreshNightShift() {
        guard let nsc = nightShift else { return }
        let active = nsc.nightShift.isActive
        let config = NSImage.SymbolConfiguration(pointSize: 15.5, weight: .semibold)
        let image = NSImage(systemSymbolName: active ? "moon.stars" : "sun.max",
                            accessibilityDescription: "Helligkeit & Night Shift")?.withSymbolConfiguration(config)
        image?.isTemplate = true
        statusItem.button?.image = image
        nsItem.state = active ? .on : .off
        nsSlider.doubleValue = Double(nsc.nightShift.strength) * 100
        nsScheduleItem.title = "    " + nsc.nightShift.scheduleDescription
        if let until = nsc.pausedUntil {
            nsPauseItem.title = "Pausiert bis \(until.formatted(date: .omitted, time: .shortened)) – fortsetzen"
            nsPauseItem.isEnabled = true
        } else {
            nsPauseItem.title = "Für eine Stunde ausschalten"
            nsPauseItem.isEnabled = active
        }
        if let app = menuFrontApp ?? NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
           id != Bundle.main.bundleIdentifier {
            nsAppItem.title = "Für „\(app.localizedName ?? id)“ deaktivieren"
            nsAppItem.representedObject = id
            nsAppItem.state = nsc.excludedApps.contains(id) ? .on : .off
            nsAppItem.isHidden = false
        } else {
            nsAppItem.isHidden = true
        }
        nsDarkItem.state = nsc.darkModeSync ? .on : .off
        nsClickItem.state = nsc.clickToggles ? .on : .off
        if let list = nsClickItem.menu?.items.last?.submenu {
            list.removeAllItems()
            let ids = nsc.excludedApps.sorted()
            if ids.isEmpty { list.addItem(NSMenuItem(title: "Keine", action: nil, keyEquivalent: "")) }
            for id in ids {
                let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
                let item = NSMenuItem(title: name, action: #selector(removeExclusion(_:)), keyEquivalent: "")
                item.representedObject = id
                item.target = self
                item.toolTip = "Klicken zum Entfernen"
                list.addItem(item)
            }
        }
    }

    private func refresh() {
        refreshNightShift()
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
        splitItem.state = controller.splitDayNight ? .on : .off
        periodItem.title = controller.isNight ? "    Gerade aktiv: Nacht (Night Shift)" : "    Gerade aktiv: Tag"
        periodItem.isHidden = !controller.splitDayNight
        let n = controller.displays.count
        displaysItem.title = n == 0 ? "Keine steuerbaren Monitore gefunden" : "\(n) Monitor\(n == 1 ? "" : "e") synchronisiert"
        displaysItem.toolTip = controller.displays.map(\.name).joined(separator: "\n")
        hintItem.isHidden = !(controller.eizoCount > 0 && NSScreen.screens.count > n) // a screen without control
        accessItem.isHidden = MediaKeyTap.isTrusted && keyTap.isRunning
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

    // MARK: Night Shift actions

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if nightShift?.clickToggles == true && !wantsMenu {
            nightShift?.toggle()
        } else {
            showMenu()
        }
    }

    private func showMenu() {
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        applyClickMode()
    }

    /// With click-to-toggle the menu must not be attached permanently, otherwise every click opens it.
    private func applyClickMode() {
        statusItem.menu = nightShift?.clickToggles == true ? nil : menu
    }

    @objc private func toggleNightShift() { nightShift?.toggle() }
    @objc private func nsSliderChanged() { nightShift?.nightShift.strength = Float(nsSlider.doubleValue / 100) }
    @objc private func pauseNightShift() {
        guard let nsc = nightShift else { return }
        if nsc.pausedUntil != nil { nsc.cancelPause(); nsc.nightShift.setActive(true) } else { nsc.pause(for: 3600) }
        refresh()
    }
    @objc private func toggleAppExclusion() {
        guard let id = nsAppItem.representedObject as? String else { return }
        nightShift?.toggleExclusion(for: id)
        refresh()
    }
    @objc private func removeExclusion(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        nightShift?.toggleExclusion(for: id)
        refresh()
    }
    @objc private func toggleDarkSync() { nightShift?.darkModeSync.toggle(); refresh() }
    @objc private func toggleClickMode() {
        nightShift?.clickToggles.toggle()
        applyClickMode()
        refresh()
    }

    // MARK: Actions

    @objc private func sliderChanged() {
        controller.set(slider.integerValue)
        valueLabel.stringValue = "\(controller.brightness) %"
    }
    @objc private func toggleAuto() { controller.autoMode.toggle() }
    @objc private func resetOffset() { controller.resetAutoOffset() }
    @objc private func toggleSplit() { controller.splitDayNight.toggle() }
    @objc private func setMin(_ sender: NSMenuItem) { controller.minBrightness = sender.tag; refresh() }
    @objc private func setMax(_ sender: NSMenuItem) { controller.maxBrightness = sender.tag; refresh() }
    @objc private func rescan() { controller.rediscover() }

    @objc private func grantAccess() {
        MediaKeyTap.promptForAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func toggleLogin() {
        defer { loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off }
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
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                log.notice("\(note.name.rawValue, privacy: .public)")
                if note.name == NSWorkspace.screensDidSleepNotification || note.name == NSWorkspace.willSleepNotification {
                    self?.controller.didSleep()
                }
            }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                log.notice("\(name.rawValue, privacy: .public)")
                self?.controller.didWake()   // snap to the current light as soon as a sensor answers
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.controller.rediscover() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.controller.rediscover() }
        }
    }
}
