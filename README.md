<p align="center">
  <img src="Sources/Shrinkage/Assets.xcassets/AppIcon.appiconset/icon_256.png" width="128" alt="Shrinkage app icon">
</p>

<h1 align="center">Shrinkage</h1>

<p align="center">
  Makes PDFs, images, videos, audio and Office files smaller on your Mac.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-informational" alt="Platform: macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-6-orange" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="License: MIT"></a>
  <a href="https://github.com/techneissa/Shrinkage/actions/workflows/ci.yml"><img src="https://github.com/techneissa/Shrinkage/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/techneissa/Shrinkage/releases/latest"><img src="https://img.shields.io/github/v/release/techneissa/Shrinkage?label=release" alt="Latest release"></a>
  <a href="https://github.com/techneissa/Shrinkage/stargazers"><img src="https://img.shields.io/badge/star%20on-GitHub-yellow?logo=github" alt="Star on GitHub"></a>
</p>

<p align="center">
  <a href="https://ko-fi.com/P3E528MZS0"><img src="https://ko-fi.com/img/githubbutton_sm.svg" alt="Support me on Ko-fi" height="40"></a>
</p>

Drop files in, see how small they will get, then press Shrink. Your originals are never changed.
Results go to a `compact` folder beside each file, or to a folder you choose.

<p align="center">
  <img src="docs/images/shrinkage.png" width="760" alt="Shrinkage main window showing five files shrunk from 16.1 MB to 3.9 MB">
</p>

## What It Shrinks

| Kind | Formats |
| --- | --- |
| PDF | PDF, PostScript, EPS |
| Images | JPEG, PNG, HEIC, AVIF, TIFF, GIF, WebP, PSD, camera RAW and more |
| Video | MP4, MOV, MKV, WebM, AVI, WMV and more |
| Audio | MP3, M4A, WAV, FLAC, Ogg, Opus and more |
| Documents | Word, PowerPoint, Excel, Pages, Keynote, Numbers, OpenDocument, EPUB |

## Install

Requires macOS 14 or later.

### Homebrew

```sh
brew install --cask techneissa/tap/shrinkage
```

This also installs [Ghostscript](https://www.ghostscript.com) (for PDFs) and
[ffmpeg](https://ffmpeg.org) (for formats macOS cannot read natively, such as MKV and WebM).

### Direct Download

Download the latest `Shrinkage-<version>.zip` from
[GitHub Releases](https://github.com/techneissa/Shrinkage/releases/latest), unzip it and move
`Shrinkage.app` to `/Applications`. Install the optional tools for PDFs and extra video/audio
formats:

```sh
brew install ghostscript ffmpeg
```

### Build from Source

Requires Xcode 16 or later and [Homebrew](https://brew.sh).

Install build and runtime dependencies:

```sh
brew install xcodegen just ghostscript ffmpeg
```

Clone the repository:

```sh
git clone https://github.com/techneissa/Shrinkage.git
```

Build and install into `/Applications`:

```sh
cd Shrinkage && just install --open
```

## Use

1. Drag files or folders onto the window.
2. Adjust settings as needed. The Result column updates live.
3. Press Return or click Shrink.

Need a file under a specific size? Pick a Target size, and Shrinkage finds the highest quality that
fits.

## More

- [User Guide](docs/guide.md)
- [Development](docs/development.md)

## License

[MIT](LICENSE)
