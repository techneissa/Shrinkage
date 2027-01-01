# User Guide

[Back to the README](../README.md)

## How Each Kind Shrinks

Every kind supports a **Target size** that lowers quality or resolution until the file fits under
your limit. With **Format** set to **Same**, Shrinkage keeps the original format wherever macOS or
ffmpeg can write it; otherwise the row shows what the output becomes (for example `WAV → M4A` or
`AVI → MP4`).

| Kind | Notes |
| --- | --- |
| PDF, PostScript, EPS | Downsamples embedded images; keeps vector text sharp. PostScript and EPS become PDF. |
| Images | Resizes and re-encodes while honoring EXIF orientation. PNG at 100% optimizes losslessly; lower quality reduces colors. Animated GIF/PNG and multi-page TIFF keep all frames. |
| Video | Re-encodes as HEVC or H.264. Resolution is measured on the short side (1080p = 1080 px) and never scales up. HDR stays HDR with HEVC or tone-maps to SDR. |
| Audio | Re-encodes to AAC, MP3, Opus, Ogg Vorbis, FLAC or Apple Lossless (when available). Lossless keeps sample rate, bit depth and channels. |
| Office, iWork, OpenDocument, EPUB | Re-compresses embedded images in place; text and layout stay untouched. |

## Output Rules

- **Originals are never modified.** Results go into a `compact` folder beside each file, or into a
  single folder you pick under Location.
- **Blank folder name.** Saves each result beside its original as `name-shrunk.ext`, numbering
  duplicates (`name-shrunk 2.ext`) so nothing is overwritten.
- **Larger results.** If shrinking makes a file larger and you did not change format, Shrinkage
  copies the original instead and flags the row.
- **Protected files.** Password-protected, digitally signed and DRM-protected files are refused.
  PDFs that only restrict printing or copying are shrunk while keeping their restrictions.
- **Metadata and dates.** Camera EXIF, GPS, tags, cover art, PDF info and created/modified dates
  are kept by default. Turn them off per kind, per file (right-click), or for all kinds in
  Settings › Metadata.

## Finder and Shortcuts

Right-click files or folders in Finder and choose **Quick Actions › Shrink with Shrinkage** or
**Open With › Shrinkage**.

| Shortcut | Action |
| --- | --- |
| ⌘O | Add files |
| Return or ⌘↩ | Shrink all files |
| ⌘⇧↩ | Shrink selected files |
| Escape or ⌘. | Stop shrinking |
| Space or ⌘Y | Quick Look selected files |
| ⌘⇧R / ⌘⌥R | Show selected originals / results in Finder |
| ⌘⇧O | Open last output folder |
| ⌘⌥C | Copy selected paths |
| Delete or ⌘⌫ | Remove selected rows |
| ⌘⇧⌫ | Clear list |
