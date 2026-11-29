import AppKit

// `EizoMac --probe` prints diagnostics; `EizoMac --set 40` sets all monitors once.
let args = CommandLine.arguments
if args.contains("--probe") || args.contains("--set") {
    let eizos = EizoUSBWatcher.currentDisplays()
    print("EIZO-Monitore über USB: \(eizos.count)")
    for e in eizos {
        if let i = args.firstIndex(of: "--set"), i + 1 < args.count, let v = Int(args[i + 1]) {
            e.setBrightness(v); usleep(300_000)
        }
        print("  \(e.name): " + (e.readBrightness().map { "Helligkeit \($0) %" } ?? "keine Antwort")
              + (e.readAmbientLight().map { String(format: ", Umgebungslicht %.0f lx", $0) } ?? ""))
    }
    let displays = DDC.externalDisplays()
    print("Externe Monitore (DDC/CI): \(displays.count)")
    if let i = args.firstIndex(of: "--set"), i + 1 < args.count, let v = Int(args[i + 1]) {
        for d in displays { print("\(d.name): setze \(v) % → \(d.write(vcp: DDCDisplay.vcpBrightness, value: UInt16(v)) ? "ok" : "FEHLER")") }
    } else {
        for d in displays {
            let r = d.read(vcp: DDCDisplay.vcpBrightness)
            print("\(d.name): " + (r.map { "Helligkeit \($0.current)/\($0.max)" } ?? "keine DDC-Antwort (DDC/CI am Monitor aktiv?)"))
        }
    }
    let lux = AmbientLightSensor().lux()
    print("Lichtsensor: " + (lux.map { String(format: "%.1f lx", $0) } ?? "nicht vorhanden"))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
