<p align="center">
  <img src="docs/logo.png" width="160" alt="MacNotch icon">
</p>

<h1 align="center">MacNotch</h1>

A small, open-source "dynamic island" for the MacBook notch, written in Swift and SwiftUI.

Hover over the notch to open it. Swipe with two fingers to switch pages.

## Features

| Feature | What it does |
|---|---|
| Notch island | A black island over the notch. Shows the time (left) and battery % (right) when closed. Opens on hover. |
| Two pages | **Now**: only what is running (music, timer). **More**: calendar, timer buttons, idle player. Time and battery stay on top of every page. Two-finger swipe left/right to switch. |
| Music | Song title, artist, cover art, play/pause, next, previous, and a live progress bar you can drag to seek. Works with Music, Spotify, and YouTube in Chrome or Safari. |
| Volume and brightness HUD | Replaces the macOS pop-up with a bar inside the notch. |
| Charging animation | The notch opens for 3 seconds with a pulsing bolt when you plug in. |
| Calendar | Next timed event in the next 2 days. |
| Timer | 5 / 10 / 25 minute timer. The countdown stays visible when the notch is closed. Plays a sound and opens the notch when done. |
| Settings | Turn each feature on or off, and Launch at Login. Menu bar icon → Settings… (⌘,). |

## Requirements

- macOS 15 or later
- A Mac with a notch works best. On other screens a notch-sized island is drawn at the top.

## Install

1. Download `MacNotch.dmg` from [Releases](https://github.com/MotoBwi/MacNotch/releases).
2. Open it and drag **MacNotch** into **Applications**.
3. Open MacNotch. It has no Dock icon; look for its icon in the menu bar.

### Updates

MacNotch checks GitHub Releases once a day (turn it off in Settings → Updates).
You can also use menu bar icon → **Check for Updates…**.

When a newer version exists, it shows the release notes and a **Download & Install** button.
The new DMG is downloaded, checked (same Apple developer signature + notarized), swapped in,
and MacNotch restarts. Local builds from `build-app.sh` cannot update themselves.

**Publishing an update:** bump `CFBundleShortVersionString` in `Sources/MacNotch/Info.plist`,
run `./release.sh`, then create a GitHub release with tag `v<version>` and attach `dist/MacNotch.dmg`.

### Permissions

macOS asks for these the first time a feature needs them. Every one is optional.

| Permission | Needed for | Where to change it |
|---|---|---|
| Calendars | Next event | System Settings → Privacy & Security → Calendars |
| Accessibility | Volume and brightness HUD (reading the media keys) | System Settings → Privacy & Security → Accessibility. If MacNotch is not listed, click **+** and add it. |
| Automation | Reading and controlling Music, Spotify, Chrome, Safari | Asked per app on first use |

**YouTube controls:** to see the progress bar and use play/pause/seek on YouTube in Chrome, turn on
Chrome menu → **View → Developer → Allow JavaScript from Apple Events**. Without it, only the song title and thumbnail are shown.

## Build from source

Needs Xcode or the Command Line Tools (Swift 6).

```bash
git clone https://github.com/MotoBwi/MacNotch.git
cd MacNotch
./build-app.sh        # local build: dist/MacNotch.app (ad-hoc signed)
open dist/MacNotch.app
```

For quick runs while coding:

```bash
swift run
```

### Release build (signed + notarized DMG)

Needs a **Developer ID Application** certificate and notary credentials saved once:

```bash
xcrun notarytool store-credentials MacNotch --apple-id <your-apple-id> --team-id <TEAMID>
```

Then:

```bash
./release.sh          # dist/MacNotch.dmg, signed, notarized and stapled
```

`SKIP_NOTARIZE=1 ./release.sh` signs without notarizing.

## How it works

```
AppDelegate ── menu bar icon, Settings window, MediaKeyTap
NotchController ── NotchPanel (borderless NSPanel above the menu bar)
  └─ NotchView (SwiftUI)
       ├─ CollapsedContent      time · battery %, or equalizer / timer
       ├─ ExpandedContent       header + pages (Now / More) + page dots
       └─ Peeks                 charging, volume, brightness, timer done
Managers (one per feature, ObservableObject)
  BatteryManager · CalendarManager · TimerManager · NowPlayingManager
  VolumeManager · BrightnessManager
```

| File | Role |
|---|---|
| `NotchController.swift` | Finds the notch with `NSScreen.auxiliaryTopLeftArea/RightArea`, places a borderless panel over it, and turns two-finger trackpad swipes into page changes. |
| `NotchView.swift` | All SwiftUI views: notch shape, pages, music player, progress bar, peeks. |
| `BatteryManager.swift` | IOKit power-source callbacks (level, charging, plugged in). |
| `CalendarManager.swift` | EventKit, next timed event. |
| `TimerManager.swift` | In-memory countdown. |
| `NowPlayingManager.swift` | Tries the private MediaRemote framework first, then AppleScript to Spotify, Music, and YouTube tabs in Chrome/Safari. |
| `MediaKeyTap.swift` | `CGEventTap` that catches volume and brightness keys. |
| `VolumeManager.swift` | CoreAudio output volume and mute. |
| `BrightnessManager.swift` | Built-in display brightness via the private DisplayServices framework (loaded at runtime). |
| `Settings.swift` | `@AppStorage` keys, the Settings form, and Launch at Login (`SMAppService`). |

### Notes and limits

- **Private APIs.** MediaRemote and DisplayServices are private Apple frameworks, loaded with `dlopen` so the app still runs if they change. Because of this, MacNotch cannot be on the Mac App Store.
- **MediaRemote** is blocked for third-party apps on recent macOS, so most "now playing" info comes from AppleScript.
- **Accessibility after rebuilds.** Local builds are ad-hoc signed with a fixed identifier so the permission usually survives rebuilds. If the HUD stops working, remove MacNotch from the Accessibility list with **−** and add it again.

## Troubleshooting

| Problem | Fix |
|---|---|
| Volume/brightness HUD does not appear | Check Accessibility permission (see above). Make sure the HUD is on in Settings. |
| YouTube song not shown | Allow MacNotch to control Chrome when asked (System Settings → Privacy & Security → Automation). |
| No progress bar for YouTube | Turn on "Allow JavaScript from Apple Events" in Chrome. |
| Calendar says "No access" | System Settings → Privacy & Security → Calendars → turn on MacNotch. |

## License

No license file yet. All rights reserved by the author until one is added.
