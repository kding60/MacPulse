<p align="center">
  <img src="Assets/AppIcon-1024.png" width="112" alt="MacPulse Icon" />
</p>

<h1 align="center">MacPulse</h1>

<p align="center">
  A lightweight, native macOS menu bar utility built in <strong>Swift 6 + SwiftUI</strong> combining system telemetry, safe junk cleaning, and Apple Silicon battery charge limiting — with <strong>~0% idle CPU</strong> and zero paywalls.
</p>

---

## Screenshots

| Overview | Battery & Charge Limiter |
| :---: | :---: |
| <img src="Assets/Screenshots/overview.png" width="380" alt="MacPulse Overview" /> | <img src="Assets/Screenshots/battery.png" width="380" alt="MacPulse Battery & Charge Limiter" /> |

| CPU & Top Consumers | Network & Speed Test |
| :---: | :---: |
| <img src="Assets/Screenshots/cpu.png" width="380" alt="MacPulse CPU Detail" /> | <img src="Assets/Screenshots/network.png" width="380" alt="MacPulse Network Detail" /> |

---

## Features

- **Overview**: a one-line verdict on how your Mac is doing, a live CPU trace, and a page with folded-away **Details** for each reading.
  - **CPU**: Live User/System chart, Apple Silicon die temperature (`IOHIDEventSystemClient`), uptime, the top five apps or every running process, with Quit for apps. Click an app to see what is running inside it. Details: load per core, GPU, load average, cooling.
  - **Battery & Charge Limiter**: Segmented charge ring, cycle count, health %, temperature, live wattage, 50%–100% charge limit slider, **Discharge**, and **Top Up** (uses the native macOS charge limit on macOS 26.4+, 80–100%, which keeps the adapter and external displays connected; falls back to Apple Silicon SMC keys elsewhere).
  - **Storage & Safe Junk Cleaner**: Category donut breakdown, Trash, and selective cleaning of safe regenerable caches, logs, and opt-in developer caches (Xcode `DerivedData`, Homebrew, npm, pip).
  - **Memory**: macOS memory pressure, App / Wired / Compressed breakdown, **Free up** (`purge`), and top apps or every process. Details: cached files and swap.
  - **Network**: Wi-Fi security rating (`WPA3` / `WPA2`), live Download/Upload charts, and built-in speed test (`networkQuality`). Details: channel, link speed, signal, local IP, router and DNS.
  - **Monitor Brightness**: a slider for each external monitor, sent over the video cable (DDC), that keeps dimming below the monitor's own minimum. Appears when a monitor is connected, and can be folded away.
  - **Volume & Brightness Percentage**: puts the number on the bar macOS 26 shows when you change either one. Can be turned off in Settings.
  - **Connected Devices**: Paired & connected Bluetooth peripherals with live battery percentages.
- **Minimal Battery Impact**: Event-driven `IOPSNotificationCreateRunLoopSource` (zero idle background timer wakeups), popover-gated telemetry polling, `@Observable` fine-grained view updates, and cached icons/telemetry.

---

## Installation

### Option 1 — Download `.dmg` (Recommended)
1. Download the latest **`MacPulse.dmg`** from [GitHub Releases](https://github.com/phanturne/MacPulse/releases/latest).
2. Open the DMG and drag **MacPulse.app** into **Applications**.
3. On first launch (since the app is not notarized with a paid Apple Developer ID), if macOS blocks it, open **System Settings → Privacy & Security → Open Anyway**, or run:
   ```bash
   xattr -cr /Applications/MacPulse.app
   ```

### Option 2 — Build from Source (Zero Gatekeeper Prompt)
Requires macOS 14+ and Xcode Command Line Tools (`xcode-select --install`):

```bash
git clone https://github.com/phanturne/MacPulse.git
cd MacPulse
./Scripts/build-app.sh
cp -R dist/MacPulse.app /Applications/MacPulse.app
open /Applications/MacPulse.app
```

### Enable Battery Charge Limiter & Memory Free Up
Open **MacPulse → Battery** (or **Settings**) and click **Install helper…** (or **Install…** in Settings) — macOS will prompt for your administrator password / Touch ID once to install `/usr/local/bin/macpulse-smc` with a scoped `sudoers.d` rule.

---

## Development & Tests

```bash
# Run unit tests
swift test

# Build release .app and .dmg locally
./Scripts/build-app.sh
./Scripts/build-dmg.sh

# Regenerate headless Retina screenshots
MACPULSE_RENDER_SCREENSHOTS=1 swift test --filter testRenderHeadlessScreenshots
```
