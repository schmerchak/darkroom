# Darkroom

Darkroom is a raw photo editor and library for the Mac. It is a fork of
[darktable](https://www.darktable.org/) that keeps darktable's image processing
and replaces its interface with a native one, written in SwiftUI and Metal.

It is a personal project, shared with a few friends. It is in early development,
is not made or supported by the darktable project, and does not have everything
darktable has. If you want a mature, complete editor, or use Linux or Windows,
get [darktable](https://www.darktable.org/install/).

![A photo of a rock arch on a beach, with the Adjust panel beside it and the filmstrip below](images/edit.webp)

## What it does

- **Edit:** the usual adjustments (light, white balance, presence) in one panel,
  crop and straighten, and most of darktable's modules for anything more. Edits
  are non-destructive, with undo and before/after.
- **Film:** emulation of film stocks and print papers with
  [spektrafilm](https://github.com/andreavolpato/spektrafilm), from Tri-X and
  Double-X to Portra and Kodachrome. Scanned negatives can be inverted too.
- **Organize:** folders, albums, star ratings, flags and color labels, in a grid
  or a filmstrip.
- **Import and export:** add folders where they are, copy from memory cards, or
  import from Photos. Export one photo or many, with presets.

| Film emulation | The library |
|---|---|
| ![A coastal photo rendered as Kodak Portra 400, with the film controls](images/film.webp) | ![A grid of landscape photos, with folders and ratings in the sidebar](images/grid.webp) |

The photos are in the public domain: [credits](images/CREDITS.md).

## Install

You need a Mac with Apple silicon and macOS 27.3 or later.

1. Download the zip from the
   [latest release](https://github.com/schmerchak/darkroom/releases/latest).
2. Unzip it and drag Darkroom to your Applications folder.
3. For film emulation, click **Download Film Data** once in the film controls.

## Your photos

Darkroom doesn't change your originals. It saves edits, ratings and labels in
`.xmp` files beside them, and keeps its library apart from darktable's.

darktable uses the same `.xmp` files, so editing a photo in both apps can replace
one app's edits with the other's. Try Darkroom on a copy of some photos first.

## Build it

You need Xcode with the macOS 27.3 SDK, and [Homebrew](https://brew.sh).

```bash
git clone --recurse-submodules https://github.com/schmerchak/darkroom.git
cd darkroom
brew bundle install --file .ci/Brewfile
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -DUSE_GRAPHICSMAGICK=OFF -DUSE_IMAGEMAGICK=ON -DUSE_OPENCV=OFF
cmake --build build
apple/run.sh
```

- `cd apple && swift test` runs the tests.
- `apple/scripts/release <folder>` makes an app that runs without the checkout.
- `apple/scripts/distribute <folder>` makes a notarized zip for other Macs. It
  needs an Apple Developer ID.

## How it fits together

| Folder | What is there |
|---|---|
| `apple/Sources/Darkroom` | the app |
| `apple/Sources/DarktableKit` | the Swift layer between the app and the engine |
| `apple/engine` | a small C interface to darktable |
| everything else | darktable, changed as little as possible so that its updates can be merged |

darktable's own [README](../README.md) and [developer documentation](../dev-doc/README.md)
still describe that part.

Please report problems with Darkroom
[here](https://github.com/schmerchak/darkroom/issues), not to darktable.

## License

Darkroom is free software under the [GNU General Public License](../LICENSE),
version 3 or later, as darktable is, and comes with no warranty. Nearly all of
the image processing is the work of
[darktable's contributors](../AUTHORS).
