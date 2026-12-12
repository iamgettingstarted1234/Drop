# Contributing

Thanks for helping. A few rules keep Ringdrop fast and trustworthy:

- **No network code.** Ringdrop never makes a request. Pull requests that add analytics, update checks or remote services will not be merged.
- **Prefer what macOS ships.** Reach for ImageIO, Vision, PDFKit, AVFoundation or a system tool before adding a dependency. ffmpeg is the one external tool, and it stays optional.
- **Never touch the original.** Engines write only through `JobContext`, which stages outputs and cleans up on failure.
- **Test actions on real files.** `Tests/RingdropCoreTests/Fixtures.swift` generates photos, PDFs and media. A few actions still lack one (background removal, PDF password, 720p, Opus, 7Z); new ones should not.
- **Never lower quality silently.** Copy streams when the codec already fits, keep bit depth and colour profiles, and say in the result note when something had to change (for example transparency filled with white).
- **UI tests stay off-screen.** Test geometry and state, and render snapshots with `ImageRenderer` (pin `NSAppearance` so colours do not depend on the machine). Don't open windows or send input events.

Workflow:

```bash
swift test
scripts/build-app.sh
```

How to add an action is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#adding-an-action).
