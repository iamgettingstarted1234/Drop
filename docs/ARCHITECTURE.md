# Architecture

Ringdrop has four parts. Each one depends only on those to its left.

```mermaid
flowchart LR
    subgraph Core["RingdropCore (library)"]
        Catalog["ActionCatalog<br/>which choices fit these files"]
        Converter["Converter<br/>runs one job"]
        Context["JobContext<br/>staging, naming, progress"]
        Engines["Engines<br/>Image · Vision · PDF · Media · Document · Archive"]
        Catalog --> Converter --> Context
        Converter --> Engines
    end
    subgraph UI["RingdropUI (library)"]
        Fan["FanLayout<br/>geometry + hit testing"]
        Orb["OrbController<br/>floating panel, drag lifecycle"]
        Store["JobStore<br/>queue, limits, batches"]
        Views["SwiftUI views<br/>orb, fan, menu, settings"]
    end
    App["RingdropApp<br/>status item, popover, Services"]
    CLI["ringdrop CLI"]
    Core --> UI --> App
    Core --> CLI
```

## A drop, step by step

1. **Something is being dragged.** `OrbController` watches global mouse events. When the drag pasteboard changes and holds files or file promises, the orb grows to show it is ready. This needs no Accessibility permission.
2. **Files reach the orb.** `DropView` (the panel's content view) reads the URLs. File promises from Photos, Mail or a browser get placeholder URLs with the right extension, so choices can be shown before the files exist.
3. **Choices are picked.** `ActionCatalog.actions(for:)` looks at the file kinds and at `Capabilities` (what tools and encoders this Mac has) and returns only actions that will work.
4. **The fan opens.** `FanLayout` puts the choices on quarter-circle rings around the corner, inner ring first, and resizes the panel so the orb stays still. Hit testing picks the nearest chip; the orb itself means cancel.
5. **The drop.** `JobStore.submit` splits the request into jobs (one per file, or one for merging actions), and runs them behind an async `Limiter`.
6. **A job runs.** `Converter.run` creates a `JobContext` and dispatches to an engine. Engines write to hidden staging paths that the context hands out. On success the context moves them into place under unique names; on failure or cancellation it deletes them. Cancelling a task terminates its child process.
7. **The result.** The orb shows progress, then "Saved …, 96% smaller". Clicking it reveals the files in Finder.

## Engines

| Engine | Built on | Notes |
|---|---|---|
| `ImageEngine` | ImageIO, Core Graphics | Conversions copy straight from the source (`CGImageDestinationAddImageFromSource`), keeping bit depth, colour profile and metadata. Size targets predict the largest size that fits at 70% quality from one small trial encode, refine it, then raise the quality as far as the budget allows. Metadata stripping is lossless when ImageIO can copy the source. WebP goes through `cwebp` or ffmpeg because ImageIO cannot write it. |
| `VisionEngine` | Vision | Background removal (`VNGenerateForegroundInstanceMaskRequest`) and text recognition, on the Neural Engine. |
| `PDFEngine` | PDFKit, Core Graphics | Pages render in parallel; each worker opens its own `CGPDFDocument`, since page drawing is not safe to share. Compression keeps text and vector art: PDFs with a text layer go through a Quartz filter that only recompresses images; scans are re-rendered. It refuses to write a file unless it is at least 5% smaller. Scanned pages without a text layer are read with OCR. |
| `MediaEngine` | ffmpeg + VideoToolbox / AudioToolbox | Remuxes when the codecs already fit the container. Size targets compute a bitrate, check the real size and retry with a corrected bitrate, up to four passes. 10-bit sources stay 10-bit; rotation only changes the display matrix. Normalization is two-pass EBU R128. |
| `DocumentEngine` | `textutil`, Core Text | Markdown and CSV become styled HTML first. PDFs are typeset with a Core Text framesetter onto Letter or A4 pages, picked by region. |
| `ArchiveEngine` | `ditto`, `bsdtar`, `hdiutil`, 7-Zip | Inputs are staged as APFS clones (instant, no extra space). Extraction lifts a single top-level item out of its wrapper folder and deletes symbolic links that point outside it. |

## Adding an action

1. Add a case to `Operation` in `Sources/RingdropCore/Model/Action.swift`.
2. Implement it in the matching engine. Get output paths from `ctx.output(for:suffix:ext:)` and report progress with `ctx.progress(_:)`. Return a short note or `nil`.
3. Dispatch it in `Converter.perform`.
4. Offer it in `ActionCatalog` for the right file kinds, with an id (`image.something`), a short chip title, a one-sentence detail and an SF Symbol.
5. Add a test in `Tests/RingdropCoreTests` that builds a real input with `Fixtures` and checks the output.

The CLI and the app pick it up automatically.

## Testing without a screen

`swift test` runs two suites:

- **RingdropCoreTests**: every engine on real files generated at test time (noisy photos, scanned PDFs, ffmpeg test video and tones). It also covers cancellation and cleanup.
- **RingdropUITests**: no window is ever shown. It checks fan geometry for all four corners and 1–24 choices (no overlaps, nothing clipped, the caption never covers a chip, the orb never moves), runs real batches through `JobStore`, and renders the views to `docs/screenshots/` with `ImageRenderer`. Live materials need a window, so snapshots set the `solidSurfaces` environment flag.
