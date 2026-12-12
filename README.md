
# drop

A little circle that sits in the corner of your Mac. Drag a file onto it, a fan of options pops out (jpg, under 1 MB, mp4, compress pdf, zip, that kind of thing), let go on one and the new file shows up next to the old one. That's it.

I made it for fun in about 3-4 hours.

<img src="docs/screenshots/fan-video.png" width="420">

## get it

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

## using it

Drag a file onto the circle and let go on what you want. If you let go on the circle itself the options stay open and you can just click one. The original file is never changed.

If the circle's in the way, drag it to another corner, or hide it from the eye button in the menu bar. You can also skip the circle entirely and drop files on the menu bar icon, or click it to pick files.

## how it works

Everything runs locally. Each file type maps to a list of actions (`Sources/DropCore/Model/ActionCatalog.swift`), and each action goes to an engine that wraps whatever macOS already has: ImageIO for images, PDFKit for pdfs, ffmpeg for video/audio. The fan UI is SwiftUI, and there's a CLI on top of the same core:

```
swift run drop run image.under-100kb photo.heic
```

To build it yourself: `scripts/build-app.sh --install`.

MIT.
