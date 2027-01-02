# PomodoroRing

A floating, **transparent, segmented Pomodoro timer** tweak for **jailbroken iOS / iPadOS (15.0 – 17.2+)** — built for **Dopamine (rootless `iphoneos-arm64`)** and **ElleKit**.

## Features

- **Floating transparent circle** above any study app (Readest, GoodNotes, Notability, Safari, Anki, etc.).
- **Adjustable transparency** (`5%–100%` overall opacity + `0%–70%` translucent inner slice fill).
- **Divided into customizable parts (1–16 segments):**
  - Set each part's **name**, **color** (swatches, RGB sliders, or `#HEX`), **study time**, and **break time**.
  - Control **how much of the circle each part takes** (auto-proportional to its duration, or toggle **Custom Size** weight slider).
  - Control **where each part sits** (reorder clockwise with `▲ / ▼` + rotate the entire circle with **Start Rotation** `0°–360°`).
  - Adjust **gap between parts**, **circle size** (`72–340 pt`), and **ring thickness** (`4–44 pt`).
  - Visually splits each part into **Study** (full color) and **Break** (softer tint) arcs with a live glowing progress bead.
- **Apple Pencil–friendly Touch Pass-Through (Ghost Mode):** let touches and handwriting pass right through the circle while keeping it visible on screen.
- **2 Instant Presets:** Save two complete circle layouts (parts, colors, sizes, opacity, rotation, times, and center readout) and switch between **Preset 1 / Preset 2** right from the pinned switcher at the top of the live editor or in **Settings → PomodoroRing**. Rename presets or copy one preset to the other under **Controls**.
- **Live Glassmorphic Editor:** long-press the circle to customize everything live in real time — plus a **Settings → PomodoroRing** panel so you can switch presets, show/hide the circle, or turn off Ghost Mode.
- **Drift-free timer** with optional sound chime, haptics, and auto-looping.

## Gestures

| Gesture | Action |
|---|---|
| **Single tap** | Start / Pause (one-shot ripple & pop on Start/Pause; steady still bead while running) |
| **Double tap** | Show / hide today's sessions badge below the ring (`▾` for past days' history, scanner icon for GoodNotes 5 PDF Text Copy / OCR) |
| **Long press (on ring)** | Open live Settings editor (skipping a study phase adds elapsed study time to today) |
| **Hold Home button 2s** | Show / hide the floating ring anytime (toggleable in Controls & Settings) |
| **Drag** | Move circle anywhere on screen (position persists across rotations) |

## Installation (Dopamine / iPadOS 17.2 Rootless)

1. Download the `.deb` from **[Releases](https://github.com/cod-md/PomodoroRing/releases)** (or GitHub Actions artifacts).
2. Open the `.deb` in **Sileo** or **Zebra** and install it (requires **ElleKit** / MobileSubstrate and **PreferenceLoader**).
3. **Respring** when prompted.
4. Double-tap the floating circle to customize your parts, colors, transparency, and times — or open **Settings → PomodoroRing**.

## Building from Source (Theos Rootless)

```bash
export THEOS=~/theos
export THEOS_PACKAGE_SCHEME=rootless
make package FINALPACKAGE=1
```

Preferences are stored as JSON at `/var/mobile/Library/Preferences/com.codmd.pomodororing.json`.

## License

MIT
