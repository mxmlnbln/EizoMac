<img src="Resources/AppIcon-1024.png" width="96" align="right" alt="">

# EizoMac

A macOS menu bar app for EIZO FlexScan monitors (tested with two EV2495s on an Apple Silicon Mac mini).

- **Brightness keys** control all monitors at once, kept in sync
- **Auto brightness** from the monitors' own ambient light sensors (falls back to the Mac's sensor, or to the sun position)
- **Settings sync**: color mode, contrast, gamma, color temperature, … are mirrored between monitors (pick which in the menu)
- **Day / night brightness** (optional): separate brightness, or auto correction, while Night Shift is on
- **Night Shift** toggle, warmth, pause for an hour or per app, dark mode follows Night Shift (replaces [Shifty](https://shifty.natethompson.io))

## How it works

The EV2495 doesn't support DDC/CI, so EizoMac talks to the monitors over **USB HID**, like EIZO's Screen InStyle (protocol from [libeizo](https://github.com/markbolhuis/libeizo)). Each monitor needs a USB connection to the Mac: the USB-C video cable already carries it. A monitor on HDMI needs a USB cable, either to the Mac or to the first monitor's USB hub. For USB-C upstream on an HDMI monitor, set **KVM: Off** in the monitor's Administrator Settings.

While EizoMac is running, the monitors' own *Auto EcoView* is turned off. It is restored when you quit the app. Other monitors that support DDC/CI are controlled over DDC.

## Install

Download the latest `EizoMac-<version>.dmg` from [Releases](../../releases), drag the app to Applications and launch it. The build is ad-hoc signed (not notarized): on first launch right-click the app and choose **Open**, or run `xattr -dr com.apple.quarantine /Applications/EizoMac.app`. Accessibility access has to be granted again after each update.

## Build

Requires macOS 14+ and Xcode.

```sh
./build.sh --install   # builds, signs, copies to /Applications and launches
Scripts/release.sh     # builds an ad-hoc signed DMG (--publish: tag + GitHub release)
```

On first launch, grant **Accessibility** access so the app can catch the brightness keys. For diagnostics, run `EizoMac --probe`.

Uses private macOS APIs (IOAVService, CoreBrightness, SkyLight), so it is not suitable for the App Store.

## License

MIT
