# Replacing Finder

Not compiled or run here (no macOS/Swift toolchain in this environment). The code passes a Swift
syntax parse and was reviewed by hand; how macOS responds to each system call below has to be
confirmed on a Mac. Build the app (`scripts/build-app.sh` or `scripts/build-dmg.sh`), put it in
Applications, and try each option once.

## The first-run panel

Shown once in the first window, and again from **File Explorer › Replace Finder…**. Nothing changes
until **Apply**, and unticking an option and applying undoes it.

| Option | What it does | How |
|---|---|---|
| Use File Explorer instead of Finder | "Show in Finder" in other apps and opened folders come here | Sets the per-user `NSFileViewer` preference and makes the app the default for folders (`NSWorkspace.setDefaultApplication`). Same mechanism ForkLift and Path Finder use. |
| Start at login and stay ready | Starts hidden at login; stays running after the last window closes | Registers a login item with `SMAppService` (shown in System Settings › General › Login Items). |
| Index my home folder | Instant search by name | In-memory index, see below. |
| Quit Finder while File Explorer runs (off by default) | Finder is asked to quit when the app starts and is started again when it quits | A normal quit request; no system file is changed. |

No administrator rights, helper tools or system files are involved; everything is a per-user setting.

## What macOS does not allow

- The **Finder icon in the Dock** always starts Finder, and the **Trash in the Dock** opens in Finder.
- **Desktop icons** are drawn by Finder. With "Quit Finder" on they disappear until Finder runs again.
- Finder cannot be removed or permanently disabled; macOS starts it again when something needs it.
- Apps read the file-viewer setting when they start, so the change reaches each app at its next
  launch (log out and in to apply it everywhere). A few apps talk to Finder directly and ignore it.
- "Start at boot" is a login item: a file manager needs a user session, so it starts at login, not
  before it.

Not verified here: whether macOS hands "Show in Finder" requests to the app as an opened file or as
Finder's reveal Apple event. Both are handled (a file opens its folder with the file selected).

## Running as a background service

- Launched by the login item, the app hides itself; clicking its Dock icon shows a window.
- With no windows open it keeps only its settings, the search index and small icon caches.
  Thumbnails and list bitmaps are dropped when the last window closes and on memory pressure;
  under critical pressure the search index is dropped too and rebuilt by the next search.
- It does no periodic work: no timers, no polling.

## Search index

Designed around Apple silicon (it also works on Intel):

- **Memory:** every name sits in one contiguous buffer plus two flat arrays, about 30 MB per million
  items. No per-file objects. Capped at 2 million items / 96 MB of names.
- **Searching:** one linear pass over that buffer, split across the performance cores; typically a
  few milliseconds for a million items. Each hit is checked on disk, so deleted files never show.
- **Crawling:** `readdir` only (no per-file `stat`), at utility priority, which macOS runs on the
  efficiency cores.
- **Freshness without background work:** the index is rebuilt when a search finds it older than 60
  seconds, never on a timer. The search shows what the index knew at once and updates when the
  rebuild finishes. Rebuilds wait in Low Power Mode and when the Mac is hot.
- **Privacy:** names are held in memory only, never written to disk or sent anywhere.

Left out: hidden items, `~/Library`, the insides of packages (apps, photo libraries), `node_modules`,
`DerivedData`, `__pycache__`. Searches there, on other volumes, with hidden files shown, or with
non-ASCII characters in the query use the regular disk search as before.

## Installer (DMG)

`scripts/build-dmg.sh` builds the app and wraps it in `dist/File-Explorer-<version>.dmg` with an
Applications shortcut, using only tools that ship with macOS. With `SIGN_IDENTITY` and `NOTARIZE=1`
it signs and notarizes the image. Without a Developer ID the app is ad-hoc signed: it runs on the
Mac that built it, and other Macs will show Gatekeeper's warning.
