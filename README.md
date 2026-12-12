
# drop

A little circle that sits in the corner of your Mac. Drag a file onto it, a fan of options pops out (jpg, under 1 MB, mp4, compress pdf, zip, that kind of thing), let go on one and the new file shows up next to the old one. That's it.

I made it for fun in about 3-4 hours. It then took a lot longer than that to make it not annoying.

![drop](docs/screenshots/fan-video.png)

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

## todos

- notarize it so the first-open dance goes away
- let the circle sit anywhere along an edge, not just in corners
- remember what you picked last time and put it first

MIT.
