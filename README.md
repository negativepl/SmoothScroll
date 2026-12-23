<p align="center">
  <img src="icon.png" width="128" alt="SmoothScroll icon">
</p>

<h1 align="center">SmoothScroll</h1>

<p align="center">Smooth, trackpad-like scrolling for any mouse on macOS.<br>Free, native, no dependencies.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/settings-dark.png">
    <img src="docs/settings-light.png" width="500" alt="SmoothScroll settings window">
  </picture>
</p>

## Features

- **Smooth scrolling** in sync with your display's refresh rate
- **Momentum** that keeps pages gliding after the wheel stops
- **Acceleration** that calibrates itself to your mouse
- **Bounce at edges**, like on a trackpad
- **Settings for each app**, including turning it off
- **Modifier keys** while scrolling: ⇧ horizontal, ⌘ faster, ⌥ slower, ⌃ zoom
- English and Polish

Your trackpad is left alone. SmoothScroll only changes the mouse wheel.

## Install

Requires macOS 26 or later on Apple Silicon.

1. Download the DMG from [the latest release](https://github.com/negativepl/SmoothScroll/releases/latest) and drag **SmoothScroll** to **Applications**.
2. Open it. The app is not notarized, so if macOS blocks it, go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Turn on SmoothScroll in **Privacy & Security → Accessibility**. It needs this to read and replace mouse wheel events.

SmoothScroll lives in the menu bar. Click the mouse icon to open Settings.

**Scrolling stopped after an update?** Remove SmoothScroll from the Accessibility list, then add it again.

## Build from source

Requires the Xcode Command Line Tools with the macOS 27 SDK.

```bash
git clone https://github.com/negativepl/SmoothScroll.git
cd SmoothScroll
./create_cert.sh   # optional, once: keeps the Accessibility permission across rebuilds
./build.sh
cp -R build/SmoothScroll.app /Applications/
```

## How it works

An event tap catches mouse wheel events and ignores trackpad ones. Each notch adds to a pending distance, which is released frame by frame with exponential easing as pixel-precise scroll events. Those carry the same gesture and momentum phases a trackpad sends, so apps respond as they would to one.

## License

[MIT](LICENSE)
