# File Explorer for macOS (native)

<img src="Resources/AppIcon.png" width="128" alt="File Explorer app icon: a golden folder with a compass set into its front">

A tabbed file manager for macOS that follows the layout, menus and shortcuts of the current Windows 11
File Explorer — written in **Swift / SwiftUI / AppKit** with no web runtime and no third-party packages.

## Features

- **Tabs** (⌘T new, ⌘W close, drag a tab out to open it in a new window), multiple windows, open folders from Finder / the Dock.
- **Windows 11 chrome**: command bar (New, Cut, Copy, Paste, Rename, Share, Delete, Sort, View, Details pane, See more),
  address bar with breadcrumbs and typed paths (⌘L), search-as-you-type (⌘F), navigation pane (Quick access,
  your own categories, This PC with drives and cloud storage), details pane, status bar.
- **Views**: Extra large / Large / Medium / Small icons, List, Details, Tiles, and a Gallery that
  shows only a folder's pictures, videos and audio files as a photo wall; sorting and grouping.
  Opening a picture, video, or audio file from Gallery or any icon/thumbnail mode (Extra large / Large /
  Medium / Small) opens the in-window full-window media viewer with a filmstrip and ← / → navigation
  across media files only (right-click › Open with… launches an external app).
- **Themes** (View › Themes): Default, Windows XP, Windows 7 Aero, Windows 10, Windows 11 and Ubuntu GNOME,
  each in light and dark (Appearance: System / Light / Dark). A theme switches to its matching icon set;
  View › Icons overrides it. The Windows XP (Classic) icons are original artwork in that style.
- **Windows shortcuts**: Backspace or ⌥← = Back, ⌥→ = Forward, ⌥↑ = Up, F2 rename, F5 refresh, Del delete,
  Enter open, ⌥Enter properties, ⌘Z undo (rename, move, copy, delete), type-ahead selection.
- **Archives open like folders** — double-click a ZIP, 7Z, RAR, TAR, TAR.GZ or ISO file and browse it in the
  same tab: breadcrumbs, search, sorting and the details pane all work inside. Nothing is unpacked to browse;
  no other app or command-line tool is started. Password-protected archives ask once per session
  (ZIP legacy + AES, 7z AES-256 including hidden file names, RAR 5 AES-256 including hidden file names).
  Extract everything, or copy selected items out and paste them into a folder. See
  [docs/ARCHIVE_NOTES.md](docs/ARCHIVE_NOTES.md) for format coverage and limits.
- **Replace Finder** — on first run (and later under File Explorer › Replace Finder…) choose to send other
  apps' "Show in Finder" and opened folders here, start at login and stay ready in the background, index
  the home folder for instant search, and optionally quit Finder while the app runs. A mini browser
  stands beside every app's Open and Save dialog and sends it to the folder you pick; folder windows
  Finder opens by itself are brought into File Explorer. A menu bar switch goes back to Finder and
  to File Explorer again at any time, and a permissions page brings every macOS prompt up in one pass.
  Every choice is opt-in, per user and reversible. See
  [docs/FINDER_REPLACEMENT_NOTES.md](docs/FINDER_REPLACEMENT_NOTES.md) for what macOS does and does not allow.
- **Compress in place** — the macOS counterpart of NTFS compression (what `afsctool` and
  `ditto --hfsCompression` do), built into the app. Files keep their names and open in every app; the file
  system stores them compressed. Works on files and whole folders, and can be undone with
  **Decompress in place**. As in Windows Explorer, compressed items are listed in navy and compressed,
  password-protected archive entries in teal. See [docs/COMPRESSION_NOTES.md](docs/COMPRESSION_NOTES.md).
- **Context menu** with the icon row (Cut, Copy, Paste, Rename, Delete), Open with, View Hex (built-in hex
  viewer with search), Compress / Extract, Share, Copy as path, Open in Terminal, pin to Quick access.
- **Drag & drop** between windows, tabs, Finder and the navigation pane (⌥ = copy; same volume = move).
- **Cloud awareness** for Dropbox, OneDrive, iCloud Drive, Google Drive and Box (open on the web, make available offline).
- **Windows Explorer–style Trash**: keeps Finder-compatible entries on disk in `~/.Trash` while displaying
  original filenames (never macOS's timestamped collision suffixes), **Original location**, and **Date deleted**
  columns via `.DS_Store` (`ptbN`/`ptbL`) and a local fallback metadata store. Supports **Restore**,
  **Restore all items** (recreating missing parent folders and picking a unique name on conflict),
  **Delete permanently**, **Empty Trash**, and preserving original names when copying/moving out of Trash.
  Delete goes to the Trash and can be undone; replacing a file also goes through the Trash.

## Build

Requirements: macOS 13+, Xcode command line tools (Swift 5.9+).

```sh
swift build -c release          # binary only
swift test                      # unit tests (archive engine, in-place compression round trips)
scripts/build-app.sh            # universal "File Explorer.app" + zip in dist/ (ad-hoc signed)
scripts/build-dmg.sh            # installer disk image in dist/ (app + Applications shortcut)
```

For a Developer-ID signed, notarized build copy `.env.signing.example` to `.env.signing`, then run
`SIGN_IDENTITY="Developer ID Application: …" NOTARIZE=1 scripts/build-app.sh`.

The app icon ships prebuilt as `Resources/AppIcon.icns`. Its SVG masters and generator are in
`packaging/icon/`; `packaging/make-icon.sh` rebuilds the `.icns` after a design change
(needs `brew install librsvg`).

## Permissions

The app is not sandboxed (a file manager must reach arbitrary paths). macOS asks for access to Desktop,
Documents, Downloads and external volumes on first use. For system locations grant **Full Disk Access**
in System Settings › Privacy & Security; the app offers a shortcut when it hits a permission error.

## Privacy and security

- **No telemetry.** The app sends no analytics. Its only network request is an optional, notify-only
  check of the project's GitHub Releases page; set `FE_NO_UPDATES=1` to disable it.
- File names are validated before any rename or create; external tools (used only by Compress) are run with
  fixed paths, no shell and a minimal environment; symlinks are never followed during copy, search or size
  scans; only https URLs on known hosts are ever opened.
- **Archives are untrusted input.** They are parsed in-process by bounds-checked Swift code with hard limits
  on entry counts, header sizes, dictionary sizes and key-stretching cost. Entries with absolute or `..`
  paths are never listed or written (zip-slip); extraction never overwrites, never writes through a link,
  creates links only when they stay inside the extracted folder, ignores setuid/permission bits other than
  "executable", and copies the archive's quarantine flag to everything extracted so Gatekeeper still applies.
- **Archive passwords** are kept in memory only while the archive is open in the app. They are never written
  to preferences, logs or the session file. Files opened from inside an archive are unpacked to an
  owner-only temporary folder that is removed when the app quits.
- Preferences, per-folder view settings, and fallback Trash metadata (original name, original location, deletion date,
  and inode/device check) are stored locally in checksum-verified JSON files with redundant backups under
  `~/Library/Application Support/FileExplorer/`. Recent items hold file paths, so clear them from Home › Recent if the Mac is shared.

See [docs/MIGRATION.md](docs/MIGRATION.md) for how this differs from the Electron version, and
[docs/OPTIMIZATION_NOTES.md](docs/OPTIMIZATION_NOTES.md) for Gallery and performance notes.

## License

Apache-2.0 — see [LICENSE](LICENSE) and [NOTICE](NOTICE).
