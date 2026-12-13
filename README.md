<div align="center">

# SpooferPro iOS

**Native iOS GPS Teleport, Sidewalk Walking & Global Live Transit Simulator**

[![Build & IPA](https://github.com/muhammad3245/spoofer-ios/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/muhammad3245/spoofer-ios/actions/workflows/build-ipa.yml)
[![Test IPA](https://img.shields.io/github/v/release/muhammad3245/spoofer-ios?include_prereleases&label=Download%20Test%20IPA&color=0a84ff)](https://github.com/muhammad3245/spoofer-ios/releases/latest)
[![Issues](https://img.shields.io/github/issues/muhammad3245/spoofer-ios?label=Feedback%20%26%20Bugs&color=f59e0b)](https://github.com/muhammad3245/spoofer-ios/issues)
![Platform](https://img.shields.io/badge/iOS-18%2B-informational)
![License](https://img.shields.io/badge/License-MIT-green)

</div>

---

## 🧪 Testers Wanted — Experimental Build (`v1.0.0-test.2`)

This repository is an **early experimental test build** that ports [SpooferPro](https://github.com/muhammad3245/spoofer)'s routing and transit engine onto an open-source, free-sideloadable native iOS UI.

**We are actively looking for iPhone testers!** Because this was built cross-platform and compiled via Xcode in GitHub Actions without an attached test device yet, real-world device feedback is huge right now.

### What Would Help Most to Test
- **Sideloading & Pairing:** Testing install with **SideStore**, **AltStore**, **Sideloadly**, **Feather**, or **LiveContainer** (`RPPairing` file import, clipboard paste, or iOS 27 on-device pairing).
- **Loopback VPN & Cellular Handoff:** Connecting **StosVPN** (or **LocalDevVPN**) on Wi-Fi first, then checking if spoofing keeps holding when moving onto cellular.
- **Anti-Reset Background Guard:** Leaving the app in the background while anchored or riding a route and verifying whether GPS stays locked cleanly in Maps / Life360.
- **Movement & Transit Realism:** Trying **Sidewalk-Snapped Walking**, **Stop & Go** intersection holds, **Wait for Schedule**, **Start Early (`Start Bus & Adapt`)**, **Nearby Stops**, **Live Vehicles**, and **Next Destination (From Here)**.

> **Found a bug, UI quirk, or crash?**
> Please [open an issue on GitHub](https://github.com/muhammad3245/spoofer-ios/issues/new) and include:
> 1. Your **iPhone model & iOS version**
> 2. **Sideload method** (SideStore / AltStore / Sideloadly / LiveContainer / Xcode)
> 3. **VPN app used** (`StosVPN` or `LocalDevVPN`)
> 4. What you tapped and any error text shown in **Status** or **Settings → Security & Health Check**

---

## ✨ Features

- **Native iOS Glass UI:** Clean fullscreen Apple Maps view, draggable pins, long-press pin removal menu, smooth joystick pad, and iOS Sheets.
- **Worldwide Search & Universal Link Paste:** Searches via Apple Maps + ArcGIS World + Nominatim + Photon, and directly parses Google Maps URLs (`@lat,lon`, `!3d!4d`, `maps.app.goo.gl`), Apple Maps links, OpenStreetMap links, `geo:` URIs, and DMS coordinates.
- **Sidewalk-Snapped Walking:** Rounds sharp turns with quadratic Bezier curves and snaps walking routes to the left/right curb edge (`±1.5–6.0 m` configurable) instead of floating in the middle of the road.
- **Realistic Pacing & Static Drift:** Stop & Go intersection pauses, red-light holds, Open-Meteo elevation slope pacing, and micro-jitter drift during static holds.
- **Wi-Fi to Cellular Handoff Indicator:** Shows live `NWPathMonitor` status (`Tunnel Warm & Ready — safe to switch off Wi-Fi for Cellular` / `Active on Cellular`) plus a one-tap **Warm Tunnel** button on Wi-Fi.
- **Low Battery Anchor Guard:** Automatically pauses movement at ≤10% battery to protect your static anchor.
- **Global Live & Scheduled Transit:**
  - Powered by **Google Maps Live Web**, **Transitous (MOTIS GTFS-RT)**, **Catenary Edelweiss GTFS-RT**, and optional Google Directions API key.
  - **Hold Until Leave:** Stays anchored at origin until departure walk-out time.
  - **Wait for Schedule:** Walks to the station/stop and holds with a live countdown until departure.
  - **Start Early (Adapt):** Holds at the stop with a **Start Bus & Adapt Transfers** button that dynamically updates downstream transfers.
  - **Nearby Stops & Live Vehicles:** Scan nearby stops worldwide, tap **Spoof Now** on departures, or board live vehicles directly from the map.
- **Stay Anchored & Multi-Hop:** On arrival, your spoofed location stays safely anchored at the destination until you tap **Next Destination (From Here)** or **Reverse**.
- **Saved Places, Routines & Safety Audit:** Home & School/Work quick pins, Favorites, Recents, Multi-Stop Routines, Spoof History, GPX import/export, **Security & Health Check**, and automatic GitHub Release update alerts.

---

## 🧩 Combined Open-Source Foundations

| Component | Source Project | Why It's Used |
| :--- | :--- | :--- |
| **Native iOS UI & DVT Engine** | [`ChrisMack32/Locus`](https://github.com/ChrisMack32/Locus) (MIT) | SwiftUI / Liquid Glass layout, `Vendor/idevice` FFI, iOS 27 on-device pairing, and free-account sideload compatibility (no `NetworkExtension` entitlement needed) |
| **Stability & Anti-Reset Guard** | [`Rockykln/locsim`](https://github.com/Rockykln/locsim) (MIT) + [`SideStore/StosVPN`](https://github.com/SideStore/StosVPN) | Deadline timeouts so DVT calls never freeze the UI, Bonjour `_remotepairing._tcp` port fallback, background GPS-reset guard (`> 200 m` auto re-inject), time-zone shift alerts, and **StosVPN + LocalDevVPN** support |
| **Routing & Transit Logic** | [`muhammad3245/spoofer`](https://github.com/muhammad3245/spoofer) | Global geocoding, link parser, sidewalk Bezier smoothing, Stop & Go simulation, multi-source transit & timing modes, security audit, and release update checker |

---

## 📲 Quick Install (`.ipa`)

1. Grab the latest `.ipa` from [**Releases**](https://github.com/muhammad3245/spoofer-ios/releases).
2. Sideload it with **SideStore**, **AltStore**, **Sideloadly**, **Feather**, or **LiveContainer**.
3. Turn on **Settings → Privacy & Security → Developer Mode** on your iPhone.
4. Install **[StosVPN](https://github.com/SideStore/StosVPN)** (recommended — Apple removed `LocalDevVPN` from the App Store) and connect it (`10.7.0.1`).
5. Set up pairing once:
   - **iOS 18–26:** Generate an `RPPairing` file with [`idevice_pair`](https://github.com/jkcoxson/idevice_pair/releases) on your PC/Mac, then import or paste from clipboard in **SpooferPro → Settings**.
   - **iOS 27+:** Use **Pair on this iPhone** right inside SpooferPro.
6. Connect to **Wi-Fi** to start your session, drop a pin or pick a transit route, and teleport!

---

## ℹ️ Known Stock-iOS Limitations

- **Wi-Fi Required to Start:** Per Apple's developer tunnel stack, connect your loopback VPN (`StosVPN`/`LocalDevVPN`) and initiate spoofing while on **Wi-Fi**; once active, keep-alive can maintain it on cellular.
- **2D Coordinates Only (No Altitude Injection):** Apple's DVT `LocationSimulation` API only sends latitude and longitude on non-jailbroken iOS. Elevation/stairs phases are shown in-app and adjust walking pace realistically, while iOS GPS reports 2D lat/lon.

---

## 🛠️ Roadmap (Based on Tester Feedback)

- Improved live telemetry overlays & per-leg transit arrival notifications
- Optional Apple Shortcuts / Home Screen Widget quick-anchor controls
- Offline cached walk/transit routes for spotty subway tunnels
- Automated PR validation & signed/unsigned SideStore AltSource JSON feed (`apps.json`)

---

## 💻 Build & Test Locally

**Run `SpooferProCore` unit tests (macOS or Linux):**

```bash
swift test --package-path Packages/SpooferProCore
```

**Generate & open the Xcode project (macOS):**

```bash
brew install xcodegen
xcodegen generate
open SpooferPro.xcodeproj
```

MIT License — see [`LICENSE_LOCUS`](LICENSE_LOCUS) for upstream `Locus` / `idevice` notices.
