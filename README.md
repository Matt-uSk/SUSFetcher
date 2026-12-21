<p align="center"><img src="Resources/AppIcon.svg" width="128" alt="SUS Fetcher"></p>

<h1 align="center">SUS Fetcher</h1>

<p align="center">
  <b>Download macOS installers and IPSW firmwares from Apple, in one click</b><br>
  Native macOS app — Apple Silicon &amp; Intel, macOS 14+, zero dependencies
</p>

<p align="center">
  <a href="https://github.com/Matt-uSk/SUSFetcher/releases/latest"><img src="https://img.shields.io/github/v/release/Matt-uSk/SUSFetcher?label=Release&color=2ea44f" alt="Release"></a>
  <a href="https://github.com/Matt-uSk/SUSFetcher/releases"><img src="https://img.shields.io/github/downloads/Matt-uSk/SUSFetcher/total?label=Downloads&color=0a84ff" alt="Downloads"></a>
  <a href="https://github.com/Matt-uSk/SUSFetcher/stargazers"><img src="https://img.shields.io/github/stars/Matt-uSk/SUSFetcher?label=Stars&color=f5a623&logo=github&logoColor=white" alt="Stars"></a>
  <a href="#installation"><img src="https://img.shields.io/badge/macOS-14%2B-8e8e93?logo=apple&logoColor=white" alt="macOS 14+"></a>
  <a href="CHANGELOG.md"><img src="https://img.shields.io/badge/Changelog-view-6f42c1" alt="Changelog"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-0075ca" alt="MIT"></a>
  <a href="https://ko-fi.com/mattusk"><img src="https://img.shields.io/badge/Ko--fi-Buy%20me%20a%20coffee-FF5E5B?logo=ko-fi&logoColor=white" alt="Ko-fi"></a>
</p>

<p align="center">🇫🇷 <a href="README.fr.md">Version française</a></p>

Native macOS app (Swift/SwiftUI, Universal — Apple Silicon & Intel, macOS 14+, zero dependencies) that reads the Apple Software Update catalog and downloads `InstallAssistant.pkg` **in one click** — no more right-click → Packages → InstallAssistant.pkg.

## Origin and credits

- **Inspired by [SUS Inspector](https://github.com/hjuutilainen/sus-inspector)** by Hannes Juutilainen. The concept (browsing the Apple Software Update catalog and extracting its packages) comes from there. Since SUS Inspector relies on Python 2 / PyObjC, SUS Fetcher is a complete, modern rewrite focused on downloading macOS installers. No code from SUS Inspector was reused.
- **Most of the code was written by [Claude](https://claude.ai) (Anthropic)**.
- Security and compatibility data: **[SOFA](https://sofa.macadmins.io)** by Mac Admins Open Source (Apache 2.0).
- The DFU command for Apple Silicon Macs uses **[macvdmtool](https://github.com/AsahiLinux/macvdmtool)** by the Asahi Linux contributors (Apache 2.0, see `ThirdParty/macvdmtool`).

## Features

- Sidebar: **macOS Installers** / **Other** / **iPhone** / **iPad** / **Mac** / **Downloads** (⌘1 … ⌘6)
- “InstallAssistant.pkg” button on each row, double-click, multi-selection (right-click)
- Downloads page + mini monitor at the bottom of the sidebar: progress, speed, time remaining, **pause / resume**, cancel, retry
- Confirmation before quitting while downloads are in progress
- Download queue with a configurable number of simultaneous downloads
- **Connected devices**: iPhone, iPad and any Apple device in DFU / Recovery (Apple Silicon Macs included) show up at the bottom of the sidebar, identified automatically, with their matching firmwares and an “up to date / update available” status
- **DFU mode**: put an Apple Silicon Mac or a USB-C iPad connected to this Mac into DFU (or restart it) in one click — no key combination; step-by-step button guides for iPhone / iPad
- **On This Mac**: files already downloaded, identified (even renamed), with “newer version available” badges
- Files already in the destination folder are detected (**✓ Downloaded**), even renamed (size + checksum), instead of being downloaded again
- “Other” products: package menu, saved into `<Title> <version> [<Product ID>]/`
- Channels: Public, Public beta, Developer beta, AppleSeed — beta-only products get a BETA badge, “Betas only” filter
- Search by title / version / build / Product ID
- **Collections**: your own renamable, reorderable sidebar sections to group macOS lines (e.g. “macOS Tahoe”, always up to date) and iPhone / iPad / Mac models — with **Download Latest Versions…** and a size / disk-space summary before starting
- **Firmwares (IPSW)** for iPhone, iPad and Apple Silicon Macs, based on [ipsw.me](https://ipsw.me): models list, versions with Apple signing status, “Signed only” filter, one-click download into `IPSW/` with **automatic checksum verification**. If ipsw.me is unreachable, the app falls back to its last saved copy, then to Apple's official restore lists (latest signed version)
- Metadata (.dist) cached in `~/Library/Application Support/SUSFetcher/`

## Settings (⌘,)

- **Language**: system / Français / English (applied instantly)
- **Appearance**: system / light / dark
- Default **download folder**
- **Apple catalog**: detected macOS version, optional custom catalog URL
- **Installer naming** and **IPSW naming**: presets or custom template, with live preview
- **Simultaneous downloads**: 1–10, the rest waits in a queue
- **Automatic sync**: per-collection, at a chosen interval, with optional removal (to the Trash) of old versions it downloaded

| Preset | Example |
|---|---|
| Original Apple name | `macOS Tahoe 26.7.1 (25H123)/InstallAssistant.pkg` |
| InstallAssistant + version + build | `InstallAssistant-26.7.1-25H123.pkg` |
| Readable (default) | `InstallermacOSTahoe-26.7.1.pkg` |
| Readable + build | `InstallermacOSTahoe-26.7.1-25H123.pkg` |

Custom template tokens: `{name}` (title without spaces), `{title}`, `{version}`, `{build}`, `{id}`.
An empty token is removed together with its separator. When the name contains no version, build or ID, each version goes in its own subfolder so installers never replace each other.

## Installation

Download the latest version from [Releases](https://github.com/Matt-uSk/SUSFetcher/releases), unzip it and drag **SUS Fetcher.app** into `/Applications`.

The app is ad-hoc signed (no Apple Developer ID), so macOS blocks it on first launch. Remove the quarantine flag once:

```bash
xattr -dr com.apple.quarantine "/Applications/SUS Fetcher.app"
```

Universal app (Apple Silicon and Intel), macOS 14 or later.

After that, SUS Fetcher **updates itself**: it checks GitHub Releases once a day (or *SUS Fetcher → Check for Updates…*) and can install the new version and relaunch in one click.

## Building from source

```bash
chmod +x build-app.sh
./build-app.sh 1.0.0      # → build/SUS Fetcher.app (Universal)
ARCHS=arm64 ./build-app.sh 1.0.0   # Apple Silicon only, faster
```

For a quick test: `swift run`. Or `open Package.swift` to work in Xcode.

## Future macOS versions

Nothing to edit or recompile. At launch, SUS Fetcher detects the latest major version published by Apple: it starts from the highest known version (the Mac's own version, the last detected one, or 27) and probes the next catalogs until the first 404. The result is remembered and shown in the status bar and in Settings.

The public catalog already includes new installers anyway (Apple also adds them to older catalogs); detection mostly matters for beta channels, whose URL contains the version number. For troubleshooting, a custom catalog URL can be entered in Settings.

## Support the project

SUS Fetcher is free and will stay that way. If it saves you time, you can buy me a coffee on **[Ko-fi](https://ko-fi.com/mattusk)** ☕ — thanks!

## Changelog

See [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE) — do whatever you want with it. The bundled `macvdmtool` helper is Apache 2.0 (`ThirdParty/macvdmtool`).
