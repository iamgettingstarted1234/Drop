
# drop

![drop](docs/assets/drop.png)

A little circle that sits in the corner of your Mac. Drag a file onto it, a fan of options pops out (jpg, under 1 MB, mp4, compress pdf, zip, that kind of thing), let go on one and the new file shows up next to the old one. That's it.

I made it for fun in about 3-4 hours. It then took a lot longer than that to make it not annoying.

## install

Grab the `.dmg` from [releases](https://github.com/iamgettingstarted1234/Drop/releases), drag Drop to Applications and open it.

macOS will block it the first time and say something about not being able to check it. That's because I haven't paid Apple for notarization, not because anything's wrong with it. Here's how to get past it, you only do this once:

- click Done on the popup (not Move to Trash)
- go to System Settings > Privacy & Security, scroll down, there's a line about Drop, hit Open Anyway
- put in your password, Open Anyway again

Right-click > Open used to work for this but doesn't on newer macOS. If you'd rather use the terminal:

```
xattr -dr com.apple.quarantine /Applications/Drop.app
```

Video and audio need ffmpeg: `brew install ffmpeg`. Images, pdfs and docs work without it. Needs macOS 14+.

## quick start

Say you have a photo straight off a phone, 4032×3024 and 14.7 MB, and some upload form wants it under 100 KB. Drag it onto the circle, let go on `≤100 KB`, and a moment later `photo-100kb.jpg` shows up next to it. On my M-series Mac that took 0.2 seconds and came out at 99 KB: it scales it down to 826×620 and drops the quality to 70%, which is about as far as you can push it before it starts looking bad. The original isn't touched.

If you let go on the circle itself the options stay open and you can just click one. If the circle's in the way, drag it to another corner, or hide it from the eye button in the menu bar. You can also skip the circle entirely and drop files on the menu bar icon, or click it to pick files.

## how it works

Everything runs locally. Each file type maps to a list of actions (`Sources/DropCore/Model/ActionCatalog.swift`), and each action goes to an engine that wraps whatever macOS already has: ImageIO for images, PDFKit for pdfs, ffmpeg for video/audio. The fan UI is SwiftUI, and there's a CLI on top of the same core, so the same thing from the terminal is:

```
swift run drop run image.under-100kb photo.jpg
```

To build it yourself: `scripts/build-app.sh --install`. `swift test` runs the tests.

## file structure

```
.
├── Package.swift                 # the Swift package: two libraries, the app, the CLI
├── Resources
│   └── Info.plist                # app name, version, Services menu entry, file types
├── Sources
│   ├── DropCore                  # all the converting, no UI. the app and the CLI both use this
│   │   ├── Converter.swift       # runs one action on some files, picks the right engine
│   │   ├── Model
│   │   │   ├── Action.swift      # what an action is (id, title, group), size parsing
│   │   │   ├── ActionCatalog.swift # which actions show up for which files
│   │   │   ├── FileKind.swift    # image / video / pdf / ... from a file's type
│   │   │   └── Formats.swift     # output formats and codecs
│   │   ├── Engines               # one per kind of work, each wraps what macOS has
│   │   │   ├── ImageEngine.swift # ImageIO: convert, resize, hit a target size
│   │   │   ├── VisionEngine.swift # Vision: text from images, background removal
│   │   │   ├── PDFEngine.swift   # PDFKit: combine, split, compress, to images
│   │   │   ├── MediaEngine.swift # ffmpeg: video and audio
│   │   │   ├── DocumentEngine.swift # txt, rtf, html, docx, odt, pdf, and markdown in
│   │   │   └── ArchiveEngine.swift # zip, tar.gz, 7z, dmg, and unpacking them
│   │   └── Support
│   │       ├── JobContext.swift  # temp outputs, naming, errors. originals are never touched
│   │       ├── Capabilities.swift # what this Mac can actually do (ffmpeg? heic?)
│   │       ├── FFmpeg.swift      # finding and probing ffmpeg
│   │       ├── ProcessRunner.swift # runs a command, cancellable, never blocks a thread
│   │       └── Markdown.swift    # small markdown and csv converters
│   ├── DropUI                    # everything you see
│   │   ├── OrbController.swift   # the corner circle: window, drags, moving it, click-through
│   │   ├── OrbViews.swift        # what the circle and the fan look like
│   │   ├── FanLayout.swift       # where each option goes on the rings, plain geometry
│   │   ├── JobStore.swift        # the queue of running conversions
│   │   ├── MenuView.swift        # the menu bar panel
│   │   ├── WelcomeView.swift     # first launch
│   │   ├── SettingsView.swift
│   │   ├── Preferences.swift     # saved settings
│   │   └── Theme.swift           # colours and animation timings
│   ├── DropApp                   # the app itself: menu bar icon, Services, startup
│   └── drop
│       └── main.swift            # the command line tool
├── Tests
│   ├── DropCoreTests             # real files in, real files out (Fixtures.swift makes them)
│   │   ├── PropertyTests.swift   # seeded random inputs, the invariants must always hold
│   │   └── ...
│   └── DropUITests               # fan geometry and the job queue, no windows opened
├── scripts
│   ├── build-app.sh              # swift build -> build/Drop.app
│   ├── make-dmg.sh               # Drop.app -> Drop-x.y.z.dmg
│   └── make-icon.swift           # draws the app icon
├── docs
│   ├── ARCHITECTURE.md           # how a drop flows through the code, how to add an action
│   ├── GUIDE.md                  # the long user guide
│   └── index.html                # the website
└── .github                       # CI, releases, contributing, security
```

Start with `ActionCatalog.swift` and `Converter.swift`, everything else hangs off those two. If you want to add a new conversion, [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) walks through it.

## todos

- notarize it so the first-open dance goes away
- let the circle sit anywhere along an edge, not just in corners
- remember what you picked last time and put it first

MIT.
