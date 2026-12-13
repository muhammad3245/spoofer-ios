<div align="center">

# SpooferPro iOS

**Native iOS GPS Teleport, Sidewalk Walking & Global Live Transit Simulator**

> **⚠️ EXPERIMENTAL TEST BUILD (`v1.0.0-test.1`)**
> This is an early iOS test build built by combining open-source iOS DVT location projects with the SpooferPro engine.
> **Please try it out, test sideloading & routes on your iPhone, and [open an issue with feedback](https://github.com/muhammad3245/spoofer-ios/issues)!**

[![Build & IPA](https://github.com/muhammad3245/spoofer-ios/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/muhammad3245/spoofer-ios/actions/workflows/build-ipa.yml)
[![Releases](https://img.shields.io/github/v/release/muhammad3245/spoofer-ios?include_prereleases&label=Test%20IPA)](https://github.com/muhammad3245/spoofer-ios/releases)
![Platform](https://img.shields.io/badge/Platform-iOS%2018%2B-0a84ff)
![License](https://img.shields.io/badge/License-MIT-green)

</div>

---

## Architecture — Best of Both Worlds

SpooferPro iOS keeps a clean native SwiftUI / Liquid Glass iOS interface while combining:

| Layer | Combined Source | What It Solves |
| :--- | :--- | :--- |
| **Native iOS UI & DVT Tunnel** | [`ChrisMack32/Locus`](https://github.com/ChrisMack32/Locus) (MIT) | Clean iOS glass HUD, MapKit map, Joystick, GPX import/export, `Vendor/idevice` FFI, iOS 27 on-device pairing, and **no `NetworkExtension` entitlement required** (so free Apple IDs can sideload with AltStore / SideStore / Sideloadly / LiveContainer) |
| **Stability & Anti-Reset Guard** | [`Rockykln/locsim`](https://github.com/Rockykln/locsim) (MIT) + [`SideStore/StosVPN`](https://github.com/SideStore/StosVPN) | Deadline timeouts so DVT calls never freeze the UI, Bonjour `_remotepairing._tcp` port fallback, **>200 m background anti-reset GPS-jump re-injection**, Time-Zone shift alerts, and **StosVPN + LocalDevVPN** support (important since Apple removed LocalDevVPN from the App Store) |
| **Simulation & Transit Engine** | [`muhammad3245/spoofer`](https://github.com/muhammad3245/spoofer) (SpooferPro) | Worldwide search (Apple Maps + ArcGIS + Nominatim + Photon) + universal Maps link/DMS parser, sidewalk-snapped walking & Bezier smoothing, Stop & Go traffic lights, Open-Meteo slope pacing, global GTFS-RT transit (**Transitous + Catenary + optional Google API**), **Wait for Schedule** & **Start Early (`Start Bus & Adapt`)**, **Nearby Stops**, **Live Vehicles**, **Next Destination (From Here)**, Security Audit & Test Release Update Check |

---

## Ported SpooferPro Features

- **Worldwide Search & Universal Link Parser**: Paste Google Maps (`@lat,lon`, `!3d!4d`, `maps.app.goo.gl`), Apple Maps, OpenStreetMap, `geo:` URIs, or DMS coordinates directly in the search bar.
- **Sidewalk-Snapped Walking & Smooth Corners**: Routes snap laterally to left/right sidewalks with quadratic Bezier turn rounding so movement stays off the center of busy roads.
- **Realistic Stop & Go + Micro-Jitter**: Simulates red-light intersection holds, corner deceleration, organic pace waves, steep incline slowdown, and subtle static hold drift.
- **Global Multi-Source Transit Engine**:
  - **Hold Until Leave**: Stays anchored at origin until it is time to walk out.
  - **Wait for Schedule**: Walks to the stop/terminal and holds with a live countdown until departure.
  - **Start Early (Adapt)**: Walks early and holds until you tap **Start Bus & Adapt Transfers**, then automatically re-routes downstream transfers.
  - **Nearby Stops & Live Vehicles**: Browse stops worldwide, tap **Spoof Now** on departures, or board live vehicles right from the map.
- **Next Destination (From Here) & Anchoring**: Upon arrival, location remains safely anchored at your destination (no real-GPS snapback) until you pick your next hop or hit Reverse.
- **Security & Setup Health Check + Test Release Checker**: Built-in audit panel (`Settings`) + optional automatic GitHub Release check on launch.

---

## Honest iOS Notes (Stock / Non-Jailbroken iPhones)

- **Wi-Fi Needed to Start**: Per iOS developer tunnel behavior (`Locus` / `LocSim`), connect **StosVPN** (or **LocalDevVPN**) and start your first spoof on **Wi-Fi**; once active, background keep-alive can keep it running on cellular.
- **Altitude Limit on Stock iOS**: Apple's DVT `LocationSimulation` protocol (`simulateLocationWithLatitude:longitude:`) only accepts 2D coordinates on non-jailbroken iOS—custom vertical stairs/elevation offset is tracked in the in-app HUD and modulates walking slope pace, but iOS system GPS reports 2D lat/lon.

---

## Install Test Build (`.ipa`)

1. Download **`SpooferPro-iOS-v1.0.0-test.1.ipa`** from [**Releases**](https://github.com/muhammad3245/spoofer-ios/releases).
2. Sideload onto your iPhone using **SideStore**, **AltStore**, **Sideloadly**, **Feather**, or **LiveContainer**.
3. Enable **Settings → Privacy & Security → Developer Mode** on your iPhone.
4. Install **[StosVPN](https://github.com/SideStore/StosVPN)** (or **LocalDevVPN**) and connect it (`10.7.0.1`).
5. Pair:
   - **iOS 18–26**: Generate an `RPPairing` file once using [`idevice_pair`](https://github.com/jkcoxson/idevice_pair/releases) on your computer, then import or paste it into **SpooferPro → Settings**.
   - **iOS 27+**: Use **Pair on this iPhone** right inside SpooferPro.
6. Connect to Wi-Fi, drop a pin or plan a transit route, and teleport!

---

## Build from Source

```bash
brew install xcodegen
xcodegen generate
open SpooferPro.xcodeproj
```

Run `SpooferProCore` unit tests anywhere (macOS or Linux):

```bash
swift test --package-path Packages/SpooferProCore
```
