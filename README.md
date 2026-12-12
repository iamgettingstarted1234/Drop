<p align="center"><img src="docs/assets/icon.png" width="112" alt="Ringdrop icon"></p>

<h1 align="center">Ringdrop</h1>

<p align="center"><b>Drop a file in the corner of your screen. Pick what it should become. Done.</b><br>
A free, open-source file converter and compressor for macOS. Everything runs on your Mac, offline.</p>

<h2 align="center"><a href="https://github.com/iamgettingstarted1234/Drop/releases/latest">Download for Mac</a></h2>

<p align="center">Needs macOS 14 or later. Free. No account.</p>

## Quick start

1. **Install.** Open the downloaded `.dmg` and drag Ringdrop to Applications. The first time, double-click it, close the warning, then allow it in System Settings > Privacy & Security > **Open Anyway** (it is not notarized yet).
2. **Drag a file** to the circle in the corner of your screen. A fan of choices opens, picked for what you are holding.
3. **Let go on a choice.** The new file appears next to the original. The original is never changed.

No dragging? Click the Ringdrop icon in the menu bar and choose files instead.

<p align="center">
  <img src="docs/screenshots/fan-video.png" width="420" alt="The Ringdrop fan open over a video, with 'under 10 MB' highlighted">
  <img src="docs/screenshots/fan-photo-light.png" width="420" alt="The Ringdrop fan open over a photo in light mode, with 'under 100 KB' highlighted">
</p>

**New to Ringdrop? Read the step-by-step guide: [Ringdrop from A to Z](docs/GUIDE.md).** It covers install, every way to use it, what each choice does, settings and troubleshooting.

Prefer a script? Every action is also a command: `ringdrop run image.under-100kb *.heic`.

## Why Ringdrop

| | Ringdrop | Typical paid converter apps |
|---|---|---|
| Price | Free, MIT licensed | One-time or subscription |
| Source | Open, auditable | Closed |
| Privacy | No network access at all (no license checks, no update pings) | Usually phone home for licensing |
| Video encoding | Apple VideoToolbox hardware encoders | Often software encoding |
| Size targets | Measured after encoding; videos are re-encoded at a corrected bitrate (up to four passes), photos keep the most pixels that fit | Best effort |
| Many files | Parallel queue, cancel any job | Usually one at a time |
| Quality | Keeps 10-bit video, 24-bit audio, colour profiles and orientation; PDF compression never rasterises text | Varies |
| Smart choices | Remuxes MOV→MP4 when the codecs allow, rotates video without re-encoding, copies audio already in the target codec | Re-encodes |
| Automation | CLI, Finder right-click, Swift library | GUI only |
| Safety | Results are staged and moved into place only on success; a failed or cancelled job leaves nothing behind | Varies |

## What it does

| Files | Actions |
|---|---|
| **Images** (JPG, PNG, HEIC, WebP, AVIF, TIFF, GIF, RAW…) | Convert to JPG, PNG, HEIC, WebP, AVIF · shrink under 100 KB / 500 KB / 1 MB (or any size) · resize · remove background (Vision) · read text (OCR) · strip GPS and camera data, losslessly · combine into PDF. Conversions copy from the source, so 16-bit depth, colour profiles and metadata survive |
| **Video** (MP4, MOV, MKV, WebM, AVI…) | MP4 / MOV (lossless remux when possible) · HEVC, 10-bit kept for HDR sources · WebM · under 10 MB / 25 MB, size checked · 720p · GIF with an optimized palette · extract MP3 / M4A · mute · still frame · rotate without re-encoding |
| **Audio** (MP3, M4A, WAV, FLAC, Opus…) | Convert between formats (24-bit kept for lossless targets, streams copied when already in the right codec) · two-pass loudness normalization to −16 LUFS · join files in order |
| **PDF** | Compress (two strengths; text and vector art stay sharp, only images are recompressed; scans re-render on every core) · pages to JPG / PNG · text out, with OCR for scanned pages · split · merge with images · rotate · password-protect (CLI) |
| **Documents** (Word, RTF, ODT, Markdown, HTML, CSV, text) | Convert to PDF (paginated), HTML, TXT, DOCX, RTF, ODT. Markdown and CSV become styled pages |
| **Archives and folders** | ZIP, TAR.GZ, DMG, and 7Z when 7-Zip is installed · extract ZIP, TAR.*, 7Z, RAR, DMG and more, without a pointless extra wrapper folder |

## Measured speed

Release build on an Apple Silicon MacBook, measured with the `ringdrop` CLI:

| Task | Before → after | Time |
|---|---|---|
| 12 MP photo to under 100 KB | 14.7 MB → 99 KB | 0.2 s |
| Same photo to under 1 MB (1919 px wide) | 14.7 MB → 1 MB | 0.6 s |
| Photo to HEIC | 14.7 MB → 9.1 MB | 0.2 s |
| MOV to MP4 (remux, no quality loss) | 26.6 MB → 26.6 MB | 0.1 s |
| 20 s 1080p video to under 10 MB | 26.6 MB → 9.7 MB | 1.3 s |
| Same video to HEVC (hardware) | 26.6 MB → 19.8 MB | 2.4 s |
| 4 photos merged into one PDF | 58.9 MB → 10.1 MB | 1.4 s |
| That PDF, compressed | 10.1 MB → 873 KB | 0.2 s |

Your results will differ with your files and your Mac.

## Install

Requirements: macOS 14 or later.

### Option 1: download the app

1. Download `Ringdrop-<version>.dmg` from the [latest release](https://github.com/iamgettingstarted1234/Drop/releases/latest).
2. Open it and drag **Ringdrop** to **Applications**.
3. The app is not notarized, so open it the first time: double-click it, close the warning, then System Settings > Privacy & Security > **Open Anyway** and confirm. (On macOS 14 only, right-click > **Open** also works.) Terminal: `xattr -dr com.apple.quarantine /Applications/Ringdrop.app`
4. For video and audio: `brew install ffmpeg`. Images, PDFs, documents and archives need nothing else. WebP output needs `cwebp` or ffmpeg with libwebp.

Full walkthrough with pictures: [docs/GUIDE.md](docs/GUIDE.md).

### Option 2: build from source

Requires Xcode 16 or later (Swift 6).

```bash
git clone https://github.com/iamgettingstarted1234/Drop.git ringdrop && cd ringdrop
brew install ffmpeg webp        # video, audio and WebP
scripts/build-app.sh --install  # builds Ringdrop.app and copies it to /Applications
```

Ringdrop lives in the menu bar; the drop target appears in the bottom-right corner (change it in Settings). To get **Convert with Ringdrop** in Finder's right-click menu, enable it once in System Settings > Keyboard > Keyboard Shortcuts > Services.

### Command line

The CLI ships inside the app (`Ringdrop.app/Contents/Resources/bin/ringdrop`) or runs straight from the repo:

```bash
swift run ringdrop doctor                      # which tools and formats this Mac supports
swift run ringdrop photo.heic                  # list what you can do with a file
swift run ringdrop run image.under-250kb *.heic
swift run ringdrop run video.under-8mb clip.mov -o ~/Desktop/small
swift run ringdrop run pdf.combine scan1.pdf scan2.pdf receipt.jpg
swift run ringdrop run pdf.protect contract.pdf --password "correct horse"
```

Custom sizes work for any id: `image.under-<size>`, `video.under-<size>`, `image.max-<pixels>`, `video.<height>p`.

## Architecture

```
RingdropCore   conversion library: catalog, engines, job staging     (no UI, fully tested)
RingdropUI     the corner fan, job queue and menu, as SwiftUI          (tested off-screen)
RingdropApp    menu bar launcher: status item, popover, Finder Services
ringdrop       command-line tool on top of RingdropCore
```

Each engine wraps the best tool macOS already has: ImageIO, Vision, PDFKit and Core Text are built in; ffmpeg handles video and audio with Apple's hardware encoders. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full picture and how to add an action.

## Development

```bash
swift test                 # 58 tests: the engines on real generated files, plus UI geometry and snapshots
scripts/build-app.sh       # build/Ringdrop.app
```

UI tests never open a window: they check the fan's geometry for every corner and choice count, run real batches through the queue, and render each screen to `docs/screenshots/`.

## Privacy

Ringdrop makes no network requests. Files are read from and written to your disk only, and nothing is logged or collected.

## License

MIT. See [LICENSE](LICENSE). ffmpeg, if you install it, is under its own license (LGPL/GPL depending on the build).
