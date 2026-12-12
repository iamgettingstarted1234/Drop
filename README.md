# ringdrop

A little circle that sits in the corner of your Mac. Drag a file onto it, a fan of options pops out (jpg, under 1 MB, mp4, compress pdf, zip, that kind of thing), let go on one and the new file shows up next to the old one. That's it.

I made it for fun in about 3-4 hours. There are a hundred apps that do this already, I just wanted my own.

<img src="docs/screenshots/fan-video.png" width="420">

## get it

Grab the `.dmg` from [releases](https://github.com/iamgettingstarted1234/Drop/releases), drag it to Applications. It isn't notarized, so the first time macOS will complain: go to System Settings > Privacy & Security and hit Open Anyway.

Video and audio need ffmpeg: `brew install ffmpeg`. Images, pdfs and docs work without it. Needs macOS 14+.

## how it works

Everything runs locally. Each file type maps to a list of actions (`Sources/RingdropCore/Model/ActionCatalog.swift`), and each action goes to an engine that wraps whatever macOS already has: ImageIO for images, PDFKit for pdfs, ffmpeg for video/audio. The fan UI is SwiftUI, and there's a CLI on top of the same core:

```
swift run ringdrop run image.under-100kb photo.heic
```

To build it yourself: `scripts/build-app.sh --install`.

MIT.
