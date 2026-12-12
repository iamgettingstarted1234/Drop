# Ringdrop from A to Z

Ringdrop changes a file into what you need. A photo into a smaller photo. A video into a GIF. A pile of pictures into one PDF. It is free, it runs on your Mac, and it never changes your original file.

This guide takes you from nothing to your first converted file. You do not need to know anything technical. Power users can skip to [Every way to use it](#every-way-to-use-it) and the [command line](#7-the-command-line).

**Contents**

1. [Install](#install)
2. [First launch](#first-launch)
3. [Every way to use it](#every-way-to-use-it)
4. [What each choice does](#what-each-choice-does)
5. [Where your files go](#where-your-files-go)
6. [Settings explained](#settings-explained)
7. [Troubleshooting](#troubleshooting)
8. [Privacy](#privacy)

---

## Install

You need a Mac with macOS 14 (Sonoma) or newer.

### Step 1. Download

1. Go to <https://github.com/iamgettingstarted1234/Drop/releases/latest>.
2. Under **Assets**, click the file named `Ringdrop-<version>.dmg`. The numbers in the name are the version.
3. Wait for it to finish. It lands in your **Downloads** folder.

### Step 2. Put it in Applications

1. Double-click the `.dmg` file. A small window opens.
2. Drag the **Ringdrop** icon onto the **Applications** folder in that window.
3. Close the window. You can drag the disk image to the Trash.

### Step 3. Open it the first time (important)

> **Read this step. It is the one that trips people up.**
>
> Ringdrop is free and has not been through Apple's paid notarization check. So macOS is careful the first time and may say it "cannot be opened" or "cannot verify" it. The app is not broken. You only have to tell your Mac once that you trust it.

Pick **one** of these. Method A works on every version of macOS.

**Method A: Open Anyway (macOS 15 Sequoia and newer, works on 14 too)**

1. Double-click **Ringdrop** in Applications. macOS shows a warning and refuses to open it.
2. Close the warning (click **Done** or **OK**).
3. Open **System Settings > Privacy & Security**.
4. Scroll down to the message about Ringdrop and click **Open Anyway**.
5. Enter your Mac password if asked, then confirm by clicking **Open**.

**Method B: right-click (macOS 14 Sonoma only)**

On macOS 15 and newer, right-click > Open no longer gets past this warning. On macOS 14 it does:

1. Right-click **Ringdrop** in Applications. (No right button? Hold **Control** and click.)
2. Choose **Open**, then click **Open** in the box.

**Method C: Terminal (for power users)**

```bash
xattr -dr com.apple.quarantine /Applications/Ringdrop.app
```

Then open Ringdrop as usual. You only do this once. After that it opens normally.

### Step 4 (optional). Add ffmpeg for video and audio

Photos, PDFs, documents and archives work right away. **Video and audio need a free helper called ffmpeg.** Without it, you will not see video or audio choices.

1. Install Homebrew from <https://brew.sh> if you do not have it.
2. In Terminal, run:

```bash
brew install ffmpeg
```

3. Quit and reopen Ringdrop.

WebP output (a small web picture format) needs `cwebp` (`brew install webp`) or an ffmpeg that has WebP support. If you never make WebP files, ignore this.

---

## First launch

Ringdrop has no Dock icon. It lives in two places:

- A small **circle icon in the menu bar** at the top of your screen.
- A **drop circle in a corner** of your screen (bottom-right by default).

The first time it opens, a welcome window shows three steps.

![The Ringdrop welcome window](screenshots/welcome.png)

The window has two buttons:

- **Show me the circle** points out where the corner circle is.
- **Start using Ringdrop** closes the window. You are ready.

You can open the help again later with the **?** button in the menu bar window.

---

## Every way to use it

Pick the way that feels easiest. They all give the same result.

### 1. Drag to a choice

This is the fast way. One move.

1. Start dragging a file. Any file, from Finder or the Desktop. The corner circle lights up with a glowing area around it.
2. Drag the file onto the circle. A fan of choices opens. The choices fit your file: a video gets video choices, a photo gets photo choices.
3. Move onto the choice you want. Words at the edge of the fan explain it.
4. Let go. Ringdrop starts working.

![The fan open over a video](screenshots/fan-video.png)

Changed your mind? Let go on the circle itself, or drag away. Nothing happens.

### 2. Let go on the circle, then click

Easier if you do not like to hold the mouse button down.

1. Drag a file onto the corner circle.
2. Let go **on the circle**, not on a choice. The fan stays open.
3. Click the choice you want.
4. To cancel, click anywhere else.

![Clicking a choice after letting go](screenshots/fan-picking.png)

### 3. Use the menu bar icon

No dragging needed.

1. Click the Ringdrop **circle icon in the menu bar**.
2. Click the box that says **Drop files here, or click to choose them**.
3. Pick one or more files in the window that opens, then click **Open**.
4. Click the choice you want from the list: **What do you want to make?**
5. Watch progress under **Activity**. Click **Clear** to tidy the list.

### 4. Drop files onto the menu bar icon

1. Drag a file from Finder.
2. Let go right on the Ringdrop icon in the menu bar. The icon lights up when the file is over it.
3. Pick a choice from the list that opens.

### 5. Finder right-click (Services)

1. **Once only:** open **System Settings > Keyboard > Keyboard Shortcuts > Services**. Find **Convert with Ringdrop** (it is under "Files and Folders") and tick it.
2. In Finder, right-click a file.
3. Choose **Services > Convert with Ringdrop**.
4. Pick a choice from the list.

### 6. Open With

1. In Finder, right-click a file.
2. Choose **Open With > Ringdrop**. (If you do not see it, choose **Other...** and pick Ringdrop in Applications.)
3. Pick a choice from the list.

### 7. The command line

For scripts and Terminal fans. The tool is called `ringdrop`. It is inside the app:

```bash
/Applications/Ringdrop.app/Contents/Resources/bin/ringdrop doctor
```

If you built from source, use `swift run ringdrop` instead. Some examples:

```bash
ringdrop doctor                          # what this Mac can do
ringdrop photo.heic                      # list choices for a file
ringdrop run image.under-250kb *.heic    # shrink photos under 250 KB
ringdrop run video.under-8mb clip.mov -o ~/Desktop/small
ringdrop run pdf.combine scan1.pdf scan2.pdf receipt.jpg
```

Custom sizes work for any id: `image.under-<size>`, `video.under-<size>`, `image.max-<pixels>`, `video.<height>p`.

---

## What each choice does

Choices change with the file you give Ringdrop. These are the plain-language descriptions shown in the app. Size choices (like "under 100 KB") come from your settings, so your list may differ.

### Photos

| Choice | What it does |
|---|---|
| JPG | Change it to JPG, which opens anywhere |
| PNG | Change it to PNG: sharp, keeps see-through parts |
| HEIC | Change it to HEIC: small, the iPhone's own format |
| WebP | Change it to WebP: small, made for websites |
| AVIF | Change it to AVIF: very small, for modern browsers |
| Under 100 KB (and other sizes) | Make it smaller than that size, as sharp as possible |
| 1600px (width choices come from Settings) | Make it that many pixels on its longest side |
| Cut out | Keep the subject, remove the background (PNG) |
| Private | Remove where and with what camera it was taken |
| Get text | Read the words in the picture into a text file |
| PDF / Merge | Save it as a PDF. With several files: put them together into one PDF, in this order |

![The fan open over a photo](screenshots/fan-photo-light.png)

### Videos (needs ffmpeg)

| Choice | What it does |
|---|---|
| MP4 | Make an MP4 that plays everywhere (no quality lost when possible) |
| HEVC | Same video, smaller file (HEVC) |
| MOV | Make a QuickTime movie (MOV) |
| WebM | Make a video for websites (WebM) |
| Under 10 MB (and other sizes) | Make it smaller than that size, for email and chat |
| 720p | Make it 720p, smaller and lighter |
| GIF | Make a moving picture you can share anywhere (GIF) |
| MP3 | Keep only the sound, as MP3 |
| M4A | Keep only the sound, as M4A |
| Mute | Same video with no sound |
| Photo | Save one picture from the middle of the video |
| Rotate | Turn it a quarter turn to the right, no quality lost |

### Audio (needs ffmpeg)

| Choice | What it does |
|---|---|
| MP3 | Change it to MP3, which plays everywhere |
| M4A | Change it to M4A, great on Apple devices |
| WAV | Change it to WAV, full quality for editing |
| FLAC | Change it to FLAC: full quality, smaller than WAV |
| AIFF | Change it to AIFF, full quality for Mac audio apps |
| Opus | Change it to Opus: tiny, great for voice |
| Even out | Make it as loud as podcasts and music apps (-16 LUFS) |
| Join | Put them together into one file, in this order (when you give several files) |

### PDFs

| Choice | What it does |
|---|---|
| Smaller | Make the PDF smaller; text stays sharp |
| Smallest | Make it as small as possible, for uploads |
| JPG | Turn every page into a picture (JPG) |
| PNG | Turn every page into a sharp picture (PNG) |
| Get text | Copy all the words into a text file, even from scans |
| Split | Make a separate PDF for every page |
| Rotate | Turn every page a quarter turn to the right |
| Merge | Put several PDFs together into one PDF, in this order |

### Documents (Word, RTF, ODT, Markdown, HTML, CSV, text)

| Choice | What it does |
|---|---|
| PDF | Make a PDF anyone can open and print |
| HTML | Make a web page |
| TXT | Keep just the words, as plain text |
| DOCX | Make a Word document |
| RTF | Make a document any text editor opens (RTF) |
| ODT | Make a LibreOffice document (ODT) |

### Archives and folders

| Choice | What it does |
|---|---|
| Extract | Unpack it right here |
| ZIP | Pack into one ZIP file that works everywhere |
| TAR.GZ | Pack into a .tar.gz, the usual format on Linux |
| 7Z | Pack into the smallest archive (7-Zip). Only shown if 7-Zip is installed |
| DMG | Pack into a Mac disk image (DMG) |

A choice that would not change anything is left out. For example, a JPG does not offer "JPG". If Ringdrop shows "can't change this kind of file yet", it does not handle that file type.

---

## Where your files go

- The new file appears **next to the original**, with a short word added to the name. For example `photo.heic` shrunk under 100 KB becomes `photo-100kb.jpg`.
- Your **original is never changed or deleted.**
- If a job fails or you cancel it, nothing half-finished is left behind.
- When it finishes, the corner circle says **Saved** and how much smaller the file got. **Click the circle** to show the new file in Finder.
- Prefer a different place? Choose a folder in [Settings](#settings-explained).

![The circle after a successful job](screenshots/toast-success.png)

---

## Settings explained

Open the menu bar icon, then click the **gear** button.

| Setting | What it means |
|---|---|
| Show the drop target in a screen corner | Turn the corner circle on or off. The menu bar icon always works |
| Corner | Which corner of the screen holds the circle |
| Save to | **Next to the original** (default), or a folder you choose |
| Remove location and camera data from images | Keep this on to hide where a photo was taken and with what camera. Turn it off to keep that information |
| Files at once | How many files Ringdrop works on together (1 to 16). More is faster but uses more of your Mac |
| Image sizes | The size choices shown for photos, such as `100 KB, 500 KB, 1 MB`. Separate with commas |
| Video sizes | The same, for videos, such as `10 MB, 25 MB` |
| Image widths | The pixel-width choices for photos |
| Open at login | Start Ringdrop when you log in. Works best once Ringdrop is in Applications |

At the bottom, Settings also shows where ffmpeg was found and whether hardware video encoding is on.

---

## Troubleshooting

**Nothing happens when I drag a file.**
- Check the circle is on: menu bar icon, gear, **Show the drop target in a screen corner**.
- Let go on the circle or a choice. Letting go anywhere else does nothing.
- Use the backup: click the menu bar icon and click **Drop files here** to choose the file.
- Still stuck? Quit Ringdrop (power button in the menu bar window) and open it again.

**I see no video or audio choices.**
Video and audio need ffmpeg. In Terminal run `brew install ffmpeg`, then quit and reopen Ringdrop. Settings shows "Not installed" next to ffmpeg until it is found.

**I can't open the app. macOS says it can't verify it.**
Ringdrop is not notarized by Apple. Double-click it once, close the warning, then go to **System Settings > Privacy & Security > Open Anyway** and confirm. (On macOS 14 you can right-click > Open instead.) See [Step 3](#step-3-open-it-the-first-time-important).

**There is no "Convert with Ringdrop" in the right-click menu.**
Turn it on once: **System Settings > Keyboard > Keyboard Shortcuts > Services**.

**WebP is missing.**
Install the WebP tool: `brew install webp`.

**How do I hide or move the circle?**
Right-click the circle and choose **Move Circle To** or **Hide Circle**. You can also do both in Settings (menu bar icon, then gear). To bring a hidden circle back, tick **Show the drop target in a screen corner** in Settings.

**A job says it didn't work.**
Click the circle for details. Try the same file again. Check the file opens in its own app.

**Open at login shows an error.**
Move Ringdrop into the Applications folder first, then try again.

**How do I uninstall?**
1. Click the menu bar icon, then the power button, to quit.
2. Drag **Ringdrop** from Applications to the Trash.
3. Optional: if you turned on **Open at login**, turn it off first in Settings.

Your converted files stay where they are.

---

## Privacy

Ringdrop makes no network requests. Your files are read from and written to your own disk and go nowhere else. It does not log or collect anything. The source code is open, so anyone can check this: <https://github.com/iamgettingstarted1234/Drop>.
