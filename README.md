
# drop

A little circle that sits in the corner of your Mac. Drag a file onto it, a fan of options pops out (jpg, under 1 MB, mp4, compress pdf, zip, that kind of thing), let go on one and the new file shows up next to the old one. That's it.

I made it for fun in about 3-4 hours.

<img src="docs/screenshots/fan-video.png" width="420">

## get it

1. Download `Drop-x.y.z.dmg` from [releases](https://github.com/iamgettingstarted1234/Drop/releases/latest).
2. Open it and drag **Drop** onto **Applications**.
3. Double-click Drop in Applications.

**macOS says Apple can't check it / it isn't allowed to open.** This is expected and you need to do this once. The app isn't notarized (that needs a paid Apple developer account, which this little project doesn't have), so macOS blocks it the first time. To let it through:

1. In the warning, click **Done**. Not "Move to Trash".
2. Open **System Settings > Privacy & Security** and scroll down. You'll see a line saying Drop was blocked. Click **Open Anyway**.
3. Confirm with your password or Touch ID, then click **Open Anyway** once more.

From then on it opens like any other app. Right-click > Open no longer works for this on macOS 15+, so don't bother with it. If you're comfortable in the terminal, this does the same thing in one go:

```sh
xattr -dr com.apple.quarantine /Applications/Drop.app
```

**I want video and audio too.** Those go through ffmpeg. Install it once and reopen Drop:

```sh
brew install ffmpeg
```

Images, pdfs, documents and archives work without it. Needs macOS 14+.

## use it

The first time it opens, a small welcome window shows you around. After that it lives in the menu bar and in the corner of your screen.

**Drag a file to the circle.** Start dragging any file and the corner lights up. Move onto the circle, the options fan out, let go on the one you want. The result lands next to the original, e.g. `photo-100kb.jpg`. The original is never touched. Click the circle afterwards to see the new file in Finder.

**I'm not sure which one I want.** Let go on the circle itself. The options stay open, hover them to read what each does, then click one.

**The circle is in my way.** Drag it to another corner, it snaps there and stays. To hide it, click the menu bar icon and hit the eye button, or right-click the circle > Hide Circle.

**I don't like dragging.** Click the menu bar icon, click the drop area and pick your files. You can also drop files onto the menu bar icon, or right-click a file in Finder > Open With > Drop.

**I live in the terminal.** Same engine, as a CLI:

```sh
drop actions photo.heic              # what can this file become?
drop run image.under-100kb *.heic    # every heic, under 100 KB
drop run pdf.combine a.pdf b.pdf
drop doctor                          # which tools did it find?
```

It ships inside the app at `/Applications/Drop.app/Contents/Resources/bin/drop`, or use `swift run drop ...` from a checkout.

## how it works

Everything runs locally, nothing goes over the network. Each file type maps to a list of actions (`Sources/DropCore/Model/ActionCatalog.swift`), and each action goes to an engine that wraps whatever macOS already has: ImageIO for images, PDFKit for pdfs, ffmpeg for video/audio. The fan UI is SwiftUI, and the CLI sits on the same core.

To build it yourself:

```sh
scripts/build-app.sh --install    # builds Drop.app into /Applications
swift test
```

## troubleshooting

**Nothing happens when I drag.** Check the circle isn't hidden (menu bar icon > eye button). Let go on the circle or an option; anywhere else does nothing. Quitting and reopening Drop fixes most odd states.

**No video or audio options.** ffmpeg isn't installed, or Drop can't find it. `brew install ffmpeg`, reopen Drop, and `drop doctor` will tell you what it sees.

The longer walkthrough is in [docs/GUIDE.md](docs/GUIDE.md).

## todos

- Notarize it so the first-open warning goes away
- Let the circle sit anywhere along an edge, not just in corners

MIT
