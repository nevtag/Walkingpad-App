# WalkingPad for macOS

An unofficial, native macOS application for the Skandika WalkingPad SF-2310.
It communicates directly with the treadmill over Bluetooth Low Energy and does
not require a manufacturer account or cloud service.

The application supports **English, German, French, Spanish, Portuguese,
Russian and Simplified Chinese (Mandarin)**. Project documentation is maintained
in English.

![WalkingPad dashboard in German showing the seven-day distance chart, workout metrics, and treadmill controls](docs/images/walkingpad-dashboard.png)

## Language and region

In **Options → Language**, choose **System language** (the default) or select
one of the seven languages by its native name. The window and menu-bar controls
update immediately. The choice is saved for the next launch without changing
your macOS settings or reconnecting the treadmill. Existing log entries keep
their original language; macOS supplies its own menus and permission dialogs.
English is the fallback when the system language is not supported.
Portuguese uses European Portuguese; Chinese uses Simplified Chinese (`zh-Hans`).
Numbers and chart dates follow the macOS region settings. Speed and distance
remain in km/h and km.

## Compatibility

The tested device is the Skandika SF-2310 using the legacy KingSmith transport:

- service `FEE7` (some related devices use `FE00`)
- status characteristic `FE01`
- command characteristic `FE02`
- `A2` status frames and `A6` device-profile frames

A similar product name is not proof of protocol compatibility. FTMS devices
and devices with different services or frame formats are not currently
supported. See [Adding support for another device](docs/ADDING_A_DEVICE.md) for
an evidence-based, AI-assisted extension workflow.

## Features

- BLE discovery, remembered-device reconnect and live connection diagnostics
- Live speed, elapsed time, distance and step count
- Local daily-distance history with a seven-day line chart
- Configurable speed, distance, time and step metrics in the macOS menu bar
- Start, stop and speed control from 0.5 to 6.0 km/h
- Manual, automatic and standby modes
- Configurable logarithmic manual-start ramp
- Menu-bar start/stop and speed controls
- Device-profile readback and maximum-speed configuration
- Optional GATT profile and packet diagnostics: choose **Options → Show BLE diagnostics**.
  Hiding the panel does not clear the log or affect the connection.
- No automatic restart or speed replay after a disconnect

## Requirements

- To run the app: macOS 14 or newer on an Intel or Apple Silicon Mac. Bluetooth
  permission is required to connect.
- To run the package tests: a macOS SDK and a Swift 6 or newer toolchain.
- To build the distributable app or installer: select a **full Xcode installation** that
  includes Swift 6 or newer. The packaging script uses Xcode’s asset compiler
  (`actool`), which the standalone Command Line Tools do not include.

## Build and test

```sh
swift test
xcrun --find actool
./scripts/build-installer.sh
```

This builds the app for both processors and creates one installer for both.
Open the `.pkg` to install **WalkingPad SF-2310.app** in `/Applications`.
The installer does not launch the app or change saved settings.

```text
dist/WalkingPad SF-2310.app
dist/WalkingPad-SF-2310-<version>-universal.pkg
```

To build only the universal app, run `./scripts/build-app.sh`. The app is
ad-hoc signed. The installer is unsigned and has not been notarized by Apple;
Gatekeeper can block downloaded copies. Use Developer ID signing and
notarization before distributing a trusted public installer.

The repository uses the neutral bundle identifier `org.walkingpad.sf2310`.
Distributors should replace it with a reverse-DNS identifier they control
before signing or publishing binaries. Changing the identifier creates a new
macOS preferences domain, so previously saved settings are not migrated.

## First device test

1. Fully close the vendor application on every phone or tablet that may connect
   to the treadmill.
2. Turn on the SF-2310.
3. Launch the application and grant Bluetooth access.
4. Select **Search** (German: **Suchen**) and connect the matching WalkingPad.
5. Confirm that live values update before testing controls.
6. Perform the first start/stop test with an empty belt and the physical stop
   control within reach.

The device accepts only one BLE client at a time. If another client retained
the connection, power-cycle the treadmill before trying again.

## Privacy

The application has no account, analytics or network integration. Remembered
device settings and daily distance totals are stored locally in macOS
`UserDefaults` for the application bundle identifier.

Diagnostic reports can contain a CoreBluetooth identifier, the advertised
device name and raw fitness data. Redact those fields before posting a report
publicly if you consider them private. Generated build directories are excluded
from Git because Swift build metadata may contain absolute local paths.

## Protocol background

The packet structure is based on the public reverse-engineering work in the
MIT-licensed [ph4-walkingpad](https://github.com/ph4r05/ph4-walkingpad)
project. The CoreBluetooth application in this repository is implemented in
Swift.

## Repository layout

- `Sources/WalkingPadCore`: packet framing, parsing, commands and state logic
- `Sources/WalkingPadCore/Resources`: localized UI, Bluetooth and common strings
- `Sources/WalkingPadMac`: SwiftUI/AppKit UI, persistence and CoreBluetooth
- `Tests/WalkingPadCoreTests`: deterministic protocol and state tests
- `docs/ADDING_A_DEVICE.md`: workflow for supporting another model
- `scripts/build-app.sh`: universal release app builder
- `scripts/build-installer.sh`: universal macOS installer builder

Translations use the `Common`, `UI` and `Bluetooth` string tables through the
shared `L10n` helper. Keep keys and format placeholders identical across all
seven locales. Localize system permission text in `Resources/<locale>.lproj/InfoPlist.strings`.
The build script includes the translation bundle inside the app; the package
tests check catalog completeness and formatting compatibility.

## License

No project license has been selected yet. Add a `LICENSE` file before granting
reuse or redistribution rights.
