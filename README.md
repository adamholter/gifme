# Gifme

<img width="640" height="360" alt="latest" src="https://github.com/user-attachments/assets/467f6aba-bd62-4a82-83e8-d9bd57893143" />

Gifme is a small native macOS camera-to-GIF utility. Use a global keyboard shortcut from any app, then paste the finished looping GIF directly from the clipboard.

## Features

- Choose any built-in, external, or Continuity Camera.
- Hold the shortcut to record, then release to finish.
- Double-tap the same shortcut for hands-free recording, then tap once to finish.
- Speeds every GIF up 2x and scales it to a maximum dimension of 640 pixels.
- Copies both GIF data and a file reference for broad paste compatibility.
- Includes a raw HID fallback for F13-F24 keys on the Work Louder Creator Micro 2.
- Runs from the menu bar with an optional Dock icon.
- For ten seconds after recording, press `+` and describe any visual effect in plain language.
- Uses a background Codex job (GPT-5.6 Sol, low reasoning, Fast Mode), with a click-to-pin preview and follow-up feedback.
- Runs natively on Apple Silicon and Intel Macs.

## Install

1. Download the latest DMG from [Releases](https://github.com/R44VC0RP/gifme/releases/latest).
2. Open the DMG and drag Gifme to Applications.
3. Allow Camera access when prompted.
4. Set a shortcut, such as F14 or F24.
5. Start recording. Standard shortcuts use macOS's native global-hotkey API and do not require Input Monitoring. Gifme offers Input Monitoring only as a fallback if macOS cannot register an unusual key.

Prompted effects require Codex or ChatGPT with an authenticated Codex CLI on the Mac running Gifme.

The most recent GIF is also stored at `~/Library/Caches/dev.vogel.gifme/latest.gif`.

## Develop

Gifme requires macOS 14 or later and Xcode 16 or later.

```sh
xcodegen generate
open Gifme.xcodeproj
```

Run the test suite with:

```sh
xcodebuild -project Gifme.xcodeproj -scheme Gifme -derivedDataPath .build test
```

The checked-in Xcode project is generated from `project.yml` using [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## HID Diagnostics

To inspect raw key events from a Creator Micro 2:

```sh
xcrun swiftc Tools/hid-key-monitor.swift -o .build/hid-key-monitor -framework IOKit
.build/hid-key-monitor
```

## Release

`scripts/package-release.sh` creates a universal Developer ID-signed DMG. Set `NOTARY_PROFILE` to a `notarytool` Keychain profile to notarize and staple both the app and DMG.

```sh
NOTARY_PROFILE=your-profile scripts/package-release.sh 1.1.0
```
