# File Explorer for macOS: work summary (5 December 2026)

## Status

**Nothing below has been compiled or run.** There was no Swift toolchain in the work
environment and the Mac was not connected. Every Swift file passes a syntax parse and was
reviewed by hand. Five rounds of changes are stacked on each other, so the first step is:

```sh
swift build && swift test
```

Compile errors are likely; send them back and they can be fixed quickly. Performance claims
come from reading the code, not from measurements.

Latest package: `File-Explorer-replace-Finder.zip` (contains everything listed here).

## What was added, in order

| # | Request | Result | Details in |
|---|---|---|---|
| 1 | Open archives inside the app, with passwords, no other tools | Built-in readers for ZIP, 7Z, RAR, TAR, TAR.GZ, ISO; archives browse like folders | `ARCHIVE_NOTES.md` |
| 2 | Optimize the theme engine and overall performance | Cached theme styles, far fewer redraws, cheaper lists | `OPTIMIZATION_NOTES.md` |
| 3 | A memorable app icon | Golden folder with a compass, wired into the build | `packaging/icon/` |
| 4 | Transparent compression (afsctool-style) with name colors | Compress / Decompress in place; navy and teal names | `COMPRESSION_NOTES.md` |
| 5 | Replace Finder, run at login, indexing, DMG installer | First-run panel, background mode, name index, `build-dmg.sh` | `FINDER_REPLACEMENT_NOTES.md` |
| 6 | Gallery, full-window media viewer, Hex viewer, Trash | Masonry photo wall, in-window `MediaViewer` in Gallery & icon/thumbnail modes, Hex viewer with search, Windows Explorer–style Trash (`.DS_Store` `ptbN`/`ptbL` + fallback store, Restore, Original location / Date deleted) | `OPTIMIZATION_NOTES.md` |

### 1. Archives
- Pure Swift readers running in-process; only system libraries (zlib, Compression, CommonCrypto).
- Encrypted ZIP (legacy and AES), 7z AES-256, RAR5 AES-256, including hidden file names.
- Limit: RAR4 archives can be listed, but only uncompressed entries can be extracted.
- Checked against Python reference implementations on about 50 real archives; the Swift port
  itself is untested.

### 2. Theme engine and performance
- A theme style is built once per theme and transparency level, and compares by identity.
- Preference writes (session save, column widths) no longer redraw every window.
- Pane dividers update layout only while dragging and save once on release.
- Sidebar rows no longer rebuild on every selection change or progress tick.
- Selection totals are computed once per selection change.
- Details rows recycle their row views and draw icons from a bitmap rendered once.
- Custom icon loading hardened: plain file names, regular files only, 1 MB cap.

### 3. App icon
- `Resources/AppIcon.icns` (prebuilt) and `Resources/AppIcon.png`; simplified artwork at 16 and 32 px.
- `packaging/make-icon.sh` rebuilds it from the SVG masters (needs `brew install librsvg`).
- The `.icns` structure was verified by reading it back; it has not been opened on macOS.

### 4. Compress in place
- Same on-disk format as afsctool and `ditto --hfsCompression` (zlib, 64 KiB blocks), written in-process.
- Safety: the original is never modified. A replacement is built beside it, read back through
  the file system and compared byte for byte, metadata checked, flushed, then renamed over it.
- Navy name: transparently compressed files, folders compressed with the app, entries in
  ZIP / 7Z / RAR / TAR.GZ archives. Teal name: password-protected archive entries.
- Skipped: hard-linked files, files with access control lists or resource forks, cloud-synced
  folders, protected files, files of 4 GiB or more, files that do not shrink.
- A compressed file is a replacement, so it gets a new file ID.
- zlib only; LZVN and LZFSE are not written.

### 5. Replace Finder
- First-run panel (also File Explorer › Replace Finder…), all opt-in and reversible:
  default file viewer, start at login and stay in the background, home-folder search index,
  optionally quit Finder while the app runs.
- macOS limits: the Dock's Finder icon and Trash always open Finder; desktop icons are drawn
  by Finder; "boot time" is a login item, not a boot service; other apps pick the change up at
  their next launch.
- Search index: names in one contiguous buffer (about 30 MB per million items, estimated),
  brought up to date by searches (only folders macOS reports as changed are read again), held in memory only.
- `scripts/build-dmg.sh` builds `dist/File-Explorer-<version>.dmg` with macOS's own tools.
  Without a Developer ID it is ad-hoc signed.

## Check first on the Mac

1. `swift build`, then `swift test`. The compression tests round-trip real files and are the
   only proof that this macOS accepts the format the app writes.
2. Try Compress in place on a copy of a folder before using it on real data.
3. Install the app in Applications, apply the Replace Finder panel, log out and in, then use
   "Show in Finder" from another app. Whether macOS delivers that as an opened file or as a
   reveal event is unconfirmed; both are handled.
4. Check that Details row icons look right and that the sidebar and list selection stay in
   sync (the three riskiest performance changes; `OPTIMIZATION_NOTES.md` says how to back each out).

## New files

| File | Purpose |
|---|---|
| `Sources/FileExplorer/Archive/*` | Archive engine |
| `Sources/FileExplorer/Services/TransparentCompression.swift` | Compress / decompress in place |
| `Sources/FileExplorer/Services/FinderReplacement.swift` | Default viewer, login item, Finder quit, memory relief |
| `Sources/FileExplorer/Services/NameIndex.swift` | In-memory name index |
| `Sources/FileExplorer/UI/Chrome/FinderReplacementSheet.swift` | First-run panel: choices, then permissions |
| `Sources/FileExplorer/Services/Takeover/FinderTakeover.swift` | The switch between File Explorer and Finder; routes requests from other apps |
| `Sources/FileExplorer/Services/Takeover/AccessibilitySupport.swift` | Accessibility permission, element wrapper, notification observer |
| `Sources/FileExplorer/Services/Takeover/FileDialog.swift` | Finds other apps' Open/Save dialogs and steers them |
| `Sources/FileExplorer/Services/Takeover/FinderWindowRedirect.swift` | Brings folder windows Finder opens into File Explorer |
| `Sources/FileExplorer/Services/Takeover/SystemPermissions.swift` | The permissions the options need: state, prompts, System Settings pages |
| `Sources/FileExplorer/UI/MiniBrowser/` | Mini browser panel shown beside Open/Save dialogs |
| `Sources/FileExplorer/UI/Chrome/TakeoverStatusItem.swift` | Menu bar switch |
| `Sources/FileExplorer/UI/Chrome/PermissionsChecklist.swift` | Permissions page |
| `Tests/FileExplorerTests/*` | Archive, compression and index tests |
| `scripts/build-dmg.sh`, `packaging/make-icon.sh`, `packaging/icon/*` | Installer and icon builds |

## Not included

- The saved chat page `ClaudeMacPlorerComp.mhtml` from the upload is left out of the packages.
- No third-party dependencies were added.
