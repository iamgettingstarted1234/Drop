
# drop

![drop](docs/assets/drop.png)

A little circle that sits in the corner of your Mac. Drag a file onto it, a fan of options pops out (jpg, under 1 MB, mp4, compress pdf, zip, that kind of thing), let go on one and the new file shows up next to the old one. That's it.

Basically - instead of googling "heic to jpg" and uploading your photo to some random converter site, or digging up the right ffmpeg flags again, you drop the file in the corner. Everything runs on your Mac, nothing gets uploaded anywhere. For example, a 14.7 MB photo straight off a phone, dropped on "≤100 KB", comes out at 99 KB in 0.2 seconds. It got scaled to 826×620 at 70% quality, which is about as far as you can push a photo before it starts looking bad. The original is never touched.

I made it for fun in about 3-4 hours, and then it took a lot longer than that to make it not annoying. It's not supposed to be complicated. If you want it to do something it doesn't, the code is pretty readable, change it however you like.

## usage

Grab the `.dmg` from [releases](https://github.com/iamgettingstarted1234/Drop/releases), drag Drop to Applications and open it.

Note that macOS will block it the first time and say something about not being able to check it. That's because I haven't paid Apple for notarization, not because anything's wrong with it. You only have to do this once: click Done on the popup (not Move to Trash), go to System Settings > Privacy & Security, scroll down to the line about Drop, hit Open Anyway and put in your password. Right-click > Open doesn't get you past it anymore on newer macOS. Or skip all that with:

```
xattr -dr com.apple.quarantine /Applications/Drop.app
```

Then just drag any file to the corner. If you let go on the circle itself the options stay open and you can click one instead. If the circle is in the way, drag it to another corner, or hide it from the menu bar icon. You can also drop files on the menu bar icon, or click it and pick files the normal way.

Video and audio need ffmpeg (`brew install ffmpeg`). Images, pdfs and docs work without it. Needs macOS 14+.

## code

Drop is two libraries with two small programs on top. `DropCore` does all the actual converting and knows nothing about UI: `ActionCatalog.swift` decides which options show up for which files, `Converter.swift` runs one, and `Engines/` has one file per kind of work, each a thin wrapper around what macOS already ships (ImageIO, PDFKit, Vision, textutil) plus ffmpeg for video and audio. `DropUI` is everything you see, mostly `OrbController.swift` (the circle) and `FanLayout.swift` (where the options go, plain geometry). `DropApp` is the menu bar app, and `drop` is the same thing as a command line tool:

```
swift run drop run image.under-100kb photo.jpg
```

To build the app yourself, `scripts/build-app.sh --install`. `swift test` runs the tests. If you want to add a new kind of conversion, [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) walks through it.

## todos

- notarize it so the first-open dance goes away
- let the circle sit anywhere along an edge, not just in corners
- remember what you picked last time and put it first

## license

MIT
