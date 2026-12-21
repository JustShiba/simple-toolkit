<div align="center">
  <img src="docs/images/fox.png" width="104" alt="Simple Toolkit red fox">
  <h1>Simple Toolkit</h1>
  <p>Eight native Mac utilities in one menu bar app.</p>
  <p><strong><a href="https://github.com/JustShiba/simple-toolkit/releases/latest/download/Simple-Toolkit.zip">Download for macOS ↓</a></strong> · <a href="https://github.com/JustShiba/simple-toolkit/releases/latest">Release notes</a> · <a href="docs/ru.md">Русский</a> · <a href="docs/uk.md">Українська</a></p>
  <p>macOS 13+ · Apple Silicon &amp; Intel · Swift &amp; AppKit</p>
</div>

Find something you copied three steps ago. Fix a sentence typed in the wrong keyboard layout. Jump to the right window, measure a gap on screen or check your Mac’s load without leaving your work.

**Pick the tools you use.** Each has its own switch and settings. Active tools appear in the sidebar, and the fox in the menu bar keeps them within reach.

<p align="center"><img src="docs/images/services-list-en.png" width="655" alt="The eight services in Simple Toolkit, each with its own settings and switch"></p>

## Install

1. [Download the universal ZIP](https://github.com/JustShiba/simple-toolkit/releases/latest/download/Simple-Toolkit.zip), unzip it and move **Simple Toolkit.app** to **Applications**.
2. Open the app and turn on the tools you want in **Services**. Click a row to customize it or ⓘ to read what a setting does.
3. Grant the permissions requested for each tool. The fox in the menu bar reopens the app after you close its window.

**First launch** · This build uses a local signing certificate and is not notarized by Apple. macOS may block it. Verify the download against the checksum in the release before deciding whether to open it. See [Apple’s guide to opening apps](https://support.apple.com/en-us/102445) for the per-app options. You can also build from source.

## What you can do

| Tool | Try it |
| --- | --- |
| Clipboard history | Press **⇧⌘V**, type to search, then press Return. Preview text, files and images. Regular **⌘V** still pastes the latest item. |
| Text tools | Select text and release **⌃⌥⌘** to fix the keyboard layout, for example `ghbdtn` → `привет`. **⇧⌥⌘** switches case. |
| Screen ruler | Press **⌃⌥R** and drag. Use arrow keys for pixel adjustments. Return copies dimensions, C copies a color, Esc cancels. |
| Windows & Dock | Hover over a Dock icon for previews or use **⌥Tab** to switch windows. Press Space to search. |
| Mouse & trackpad | Tune direction, speed, wheel steps, smoothing and trackpad momentum independently. |
| Keep awake | Keep the Mac awake during a presentation or download. Set a timer or battery threshold. |
| Mac monitor | Combine CPU, GPU, memory, disk, network, battery and world clocks in the menu bar. |
| Images | Crop, resize and export JPEG, PNG, WebP, lossless WebP, ICO, HEIC, TIFF, GIF, BMP and AVIF where supported. Preview the encoded result before saving. |

<details>
<summary>Preview clipboard history and search</summary>

<p align="center"><img src="docs/images/history-en.png" width="639" alt="Clipboard history with a side preview of a copied image and its source application"></p>

</details>

<details>
<summary>Preview the image editor</summary>

Paste a screenshot with ⌘V, adjust the crop and copy the result with ⌘C, or select several images in Finder and press ⌃⌥I to process them together.

![Image editor with WebP export at 50 percent](docs/images/editor.png)

</details>

Shortcuts are customizable. English, Russian and Ukrainian are included. The app follows the system language by default and falls back to English.

## Privacy and updates

Files and clipboard history stay on your Mac. There is no account, cloud sync or analytics. Clipboard history uses a local SQLite database without separate encryption. Exclude password managers and other sensitive apps before using it. See [data storage and permissions](docs/privacy.md).

**Settings → Updates** checks the latest stable GitHub release. Automatic checks are off by default. If enabled, the app checks once a day while running. Open the release page, quit Simple Toolkit from the fox menu, and replace the old app. Your settings and history are kept separately.

If a tool stops responding after an update, open **Settings → About → Check Access**. Check the path of the running copy, Accessibility and Screen Recording. You can request missing permissions there. If macOS asks you to restart, choose **Quit** in the fox menu and reopen the copy in Applications.

## Build from source

On a Mac with Swift 6.3 and the macOS 26.5 SDK (Xcode 26.5 or matching Command Line Tools), run the following from the repository root.

```sh
make test
make build
```

The app and portable ZIP appear in `dist/`. The WebP encoder is included in the repository. The first local build downloads a checksum-pinned signing tool and generates a local signing identity. Set `CODE_SIGN_IDENTITY` to use your own identity instead. Never share your signing key. Run `make preview` to exercise AppKit with sample data, or `make benchmark` to measure scroll processing.

## Feedback

[Report a bug](https://github.com/JustShiba/simple-toolkit/issues/new?template=bug.yml) or [suggest a tool](https://github.com/JustShiba/simple-toolkit/issues/new?template=idea.yml). Include your macOS version and a small example with personal data removed.

© JustShiba. All rights reserved. See [NOTICE](NOTICE.md) for third-party licenses.
