# Changelog

## 0.2.1

- The corner circle no longer blocks clicks on whatever is under it. Only
  the circle itself takes clicks; everything beside it reaches the app
  underneath, including while a job is running.
- Drag the circle to move it. It springs to the nearest corner of the
  display you let go on.
- Show or hide the circle from the eye button in the menu bar panel.

## 0.2.0

- The app is now called **Drop** everywhere: the app, the menu, the
  Finder service ("Convert with Drop"), the DMG and the command-line tool,
  which is now `drop`.
- The app identifier changed to `dev.drop.Drop`, so Drop starts fresh: the
  welcome window shows again and settings return to their defaults. If you
  had the old app, drag it to the Trash.

## 0.1.1

Fixes found by a new suite of about 240 tests, including seeded property tests.

- Splitting or merging a password-protected PDF no longer writes its pages
  out unprotected; locked PDFs are refused with a plain explanation.
- A link inside an extracted archive can no longer point outside the
  unpacked folder.
- Markdown links and images hidden behind control characters or backslash
  paths ("\u{2}javascript:", "\\host/x.png") are now caught.
- Fixed two crashes: certain text in Markdown files, and size presets such as
  "inf" or "1e19" in Settings.
- Shrinking a video to a size now notices when a retry fits, instead of
  giving up.
- UTF-8 web pages without a charset keep their accents and non-Latin text.
- 8-bit videos in some formats are no longer treated as 10-bit.
- Many conversions at once no longer slow each other down.
- "8.2 MB" in Settings means 8,200,000 bytes, repeated presets no longer
  duplicate a choice, and the result caption is no longer clipped.

## 0.1.0

First public release.

- A drop target in a screen corner. Drag a file anywhere and it grows into a
  large "Drop here" zone; let go on a choice, or let go on the circle and click
  one.
- Seven ways in: the corner circle, dropping on the menu bar icon, the menu's
  file picker, Finder Services, Open With, and the `drop` command line.
- Photos: convert to JPG, PNG, HEIC, WebP, AVIF; shrink under a size; resize;
  cut out the subject; remove location data; read text.
- Video and audio (with ffmpeg): MP4, HEVC, WebM, GIF, under a size, 720p,
  mute, rotate without re-encoding, MP3, M4A, FLAC, WAV, even out loudness.
- PDFs: compress while keeping text sharp, combine, split into images.
- Documents and archives: PDF, DOCX, ZIP, TAR.GZ, DMG and unpacking.
- A welcome window on first launch, plain-language descriptions for every
  choice, VoiceOver support and Reduce Motion support.
- Installs from a DMG.
