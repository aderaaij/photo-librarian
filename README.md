# Photo Librarian

A Mac app for managing and finding photos without handing that job to Lightroom.

**[Download](https://photolib.ardenlab.dev/download)** the newest build (macOS 26 or later), or
see [photolib.ardenlab.dev](https://photolib.ardenlab.dev). It keeps itself up to date.

**Now:** put a camera card in and pick what to import. Photos are filed by the day they
were taken (`2026/09/25`), every copy is read back and checked before it counts, and a
second copy goes to the backup drive — or waits for it, if it isn't connected. When
everything on the card is on both drives, the app says it's safe to format. It lives in
the menu bar and can open at login, so a card is picked up even with the window closed.
A click on its icon, or Control-Option-Command-P in any app, opens a small panel to find a photo in
and drag it straight out; Settings › General changes the shortcut or turns it off. A right click on
the icon has the menu.

**Next:** one place to find every photo — on the SSD, the NAS and the phone — and where every
export of it went.

Lightroom Classic stays the editor. If you use it, Settings › General › "Add imports to
Lightroom Classic" has Lightroom add each import's new photos to its catalog, where they are,
through a small plug-in the app installs (Lightroom wants it enabled once, in its Plug-in
Manager: Settings says when), and gather what came in last in a collection, Photo Librarian ›
Latest Import. Photo Librarian itself never writes a catalog.

## Getting a photo into another app

Click the menu bar icon and type a few words: the panel shows the newest photos, and then the ones
the words are found in. Drag one out, or copy it with ⌘C, into Mail, Messages, a browser or a folder;
the panel stays for the next. The cloud beside the search field (⌘2) looks in iCloud Photos instead: by name, caption,
keyword or date, with what Photos shows — an edited picture as it was edited — handed over, downloaded first
when it's only in iCloud. All Photos and Locations do the same in the window. What arrives is always a copy: the original's never moved, and never opened for an editor to
save over. Of a RAW and its JPEG it's the JPEG.

## Finding photos by describing them

"Red bike in the snow", in All Photos' search field (⌘Return) or with `photolib library find
--shows`. It's worked out on the Mac, from thumbnails: for photos you haven't scrolled past the app makes them in the background,
reading your files and changing none (Settings › General turns that off). It needs
a model that isn't part of the app: Google's
[SigLIP 2](https://huggingface.co/google/siglip2-base-patch16-256), in
[Fluid Inference's Core ML version](https://huggingface.co/FluidInference/siglip2-base-patch16-256-coreml/tree/524a5a7d666f23002853831915cf1cc13734f73f),
both under the Apache 2.0 licence. The app downloads it (784 MB, from Hugging Face) when you ask,
and never by itself: with the button under All Photos' search field or in Settings › General, or

```sh
photolib model install                      # or --from <folder>, if you have the files
```

A download that's stopped goes on where it was, every file is checked, and the app starts using
the model without a restart. Without it, everything else works the same.

## Command line

Everything the window does can be done with `photolib`, which ships inside the app and asks
the running app to do it — the same verified copies, backups and refusals:

```sh
photolib status
photolib import FUJI_X --dry-run
photolib mirrors check
photolib photos list --not-imported --day 2025-08-04
```

`--json` prints results for scripts and agents. `photolib reference` prints the manual,
also in [`docs/CLI.md`](docs/CLI.md). To put it on your PATH:

```sh
ln -s "/Applications/Photo Librarian.app/Contents/Helpers/photolib" ~/.local/bin/photolib
```

## Build

Requires Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open PhotoLibrarian.xcodeproj
```

The core logic is a Swift package with its own tests:

```sh
cd PhotoLibrarianCore && swift test
```

## Release

`Tools/release.sh` builds the copy other people can open: signed with a Developer ID
certificate, notarised by Apple, and zipped into `build/Release`. Its header says what has to
be set up once; `--no-notarize` stops short of Apple. `Tools/publish.sh` makes that zip a
GitHub release, with the feed that offers it to the copies already out (Sparkle); what's new
goes in `docs/releases/<version>.md` first. Only a copy `release.sh` made looks for updates.

`Site/` is the page at [photolib.ardenlab.dev](https://photolib.ardenlab.dev), whose
`/download` and `/appcast.xml` lead to the newest release.

See `CLAUDE.md` for how it works and the rules it keeps.