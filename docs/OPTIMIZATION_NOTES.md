# Gallery, big files, search index and loading (22 December 2026)

Checked on Linux, not on a Mac. Every file passes a Swift syntax parse. The list logic, query
parser and name index were compiled and their tests run there. Everything that uses AppKit,
SwiftUI, Quick Look or FSEvents has not been compiled: run `swift build && swift test` first.

## Gallery and big files

- **Gallery** is a `ViewMode` drawn by the existing icon grid. `ItemOrdering.Settings.mediaOnly`
  filters the list, so sorting, grouping, search results and archives work as in other views.
- **Photo wall:** `MasonryGeometry` places each picture in the shortest column; `MasonryLayout` hands
  the frames to the grid. Shapes come from file headers (`MediaShapes`), read in batches in display
  order. Cloud files that are not on the Mac are skipped, because reading them would download them.
- **Viewer:** `MediaViewer` covers the window while `ExplorerModel.viewedItem` is set. It decodes to
  the screen's size (4096 px at most), and one file at a time. The details pane and the viewer share
  `PreviewLoader.loadMedia`. It opens from Gallery and icon/thumbnail modes (`extraLarge`, `large`,
  `medium`, `small`), and steps/filmstrips strictly through `ExplorerModel.viewerMediaItems`. The strip
  below reuses the grid's recycled cells.
- Items a view stops showing also leave the selection (`setLayout`). Before, hiding hidden items
  kept them selected, so Delete could act on files that were not on screen.
- Files of 32 MB and more show Quick Look's rough thumbnail first, then the real one. Files Quick
  Look cannot draw are remembered instead of being opened again on every scroll.
- When a file only changes in place (a download being written), the grid redraws that cell. It
  used to reload everything, which restarted every thumbnail still being made.
- The details pane waits 80 ms before opening a file, so arrowing past large files skips them, and
  it no longer reads undecodable images over 25 MB into memory.
- The thumbnail cache counts real bitmap sizes toward its limit, now 128 MB (it was 48 MB)
  because gallery pictures are larger. It is still emptied in the background and under memory pressure.

## Search index

| Before | Now |
|---|---|
| Any search more than 60 s after the last one crawled the whole home folder again. | FSEvents reports changed folders and only those are read again. A full crawl runs at most once an hour, or when macOS says it lost track. |
| Hits were capped before they were filtered by folder, so a search in a subfolder could miss files when the word was common elsewhere. | A folder's items are one range of the index, and only that range is scanned. |
| `report 2024` matched only that exact text; `.pdf` and `ext:pdf` did not work. | Same query rules as the disk search. Size filters still go to the disk. |
| Hits were checked on disk one at a time. | Checked in parallel. |

The disk-search index (`FileIndexWorker`) visits only the searched subtree instead of filtering
every entry it holds while the lock is taken.

## Loading and sorting

- Folders of 4,000 items and more are sorted on all cores.
- A silent refresh that finds nothing changed stops there: no sort, no index update, no redraw.
- Recording a listing in the index moved off the main thread.

## Measured (Linux, 2 cores, 183,300 files in 3,300 folders)

Full crawl 97-116 ms; update after 3 changed folders 46-53 ms (the disk cache was warm, so a real
crawl costs more). Sorting 60,000 names: 2.5-3.4 s on one core, 1.8-1.9 s on two. The scan itself is
about twice as slow per name as before (7-10 ms against 3-5 ms on one core) because it matches
several words.

# Theme engine and UI performance pass (December 2026)

Not compiled here (no macOS/Swift toolchain in this environment). Every changed file passes a
Swift syntax parse and was reviewed by hand; run `swift build && swift test` first and send any
compiler errors back.

## Theme engine

| Before | Now |
|---|---|
| `RootView.theme` rebuilt the whole `ThemeStyle` (new colors, new gradients) on every access, several times per update, for every model change. | Styles are resolved once per theme + glass level and cached in `ThemeManager.resolvedStyle(for:transparency:)`. SwiftUI and the AppKit lists share the same value. |
| `ThemeStyle` was not `Equatable`, so SwiftUI could not tell that the style it was handed was the same one. | `ThemeStyle` carries an `id` (theme + glass level) and compares by it, so `@Environment(\.theme)` readers are not invalidated when nothing changed. |
| Three near-identical 21-argument initializers applied the transparency levels. | One code path: copy the base style, change only the tokens that differ (`applying(_:)` / `applyChromeGlass(_:)`). The opacity tables are named values (`ChromeOpacity.low/.medium/.high`). Same numbers as before, so every theme looks the same. |
| `Fill.gradient` built a `LinearGradient` on each access. | Built once when the fill is created. |
| `ThemeManager.apply` reassigned `NSApp.appearance` on every theme or transparency change, which makes AppKit re-resolve every view. | Only assigned when the appearance actually changes. |
| The Details table allocated a new `ThemedRowView` for every row it displayed. | Row views are recycled through `makeView(withIdentifier:)`. |
| Theme icons are SVG; a recycled Details row re-rendered the vector each time it was drawn. | `IconProvider.listIcon(for:)` hands list rows an 18 pt bitmap rendered once (about 5 KB each, dropped with the source icon and on theme change). The icon grid and preview still use the vector image. |

## Redraw storms

The app has one `ObservableObject` per window, so every published change re-evaluates every view
that observes it. These were the changes that fired most often for no visible effect:

- **Preferences forwarding.** Any preference write redrew every view in every window. That included
  the session snapshot written 300 ms after each navigation and every column-width drag event.
  The model now forwards only settings a view displays (`Prefs.displayedSettings`).
- **Pane dividers.** Dragging the sidebar or preview divider wrote the shared preference on every
  mouse event. The width is now local view state during the drag and saved once on release.
- **Navigation tree.** Every sidebar row observed the whole model, so an arrow-key press in the file
  list rebuilt the entire tree. Rows now take plain inputs (`NavigationTreeContext`: current path,
  tree revision, icon revision, pinned paths) and are skipped when those are unchanged.
- **Tree loading bookkeeping** (`treeLoadingPaths`) is no longer `@Published`; no view shows it.
- **Selection.** `selectedItems` sorted the selection on every call and the status bar re-summed
  sizes on every update. Both now come from one cached `SelectionDigest`, rebuilt only when the
  selection or the listing changes. The file lists skip their selection sync unless
  `selectionRevision` or the listing changed (it used to resolve every selected path on each
  progress tick).

## Hardening (custom icon folder)

Custom icons are read from a user-chosen folder, so they are treated as untrusted input: the
name must be a plain file name, the target must be a regular file (links are followed, devices
and pipes rejected), and files over 1 MB are ignored.

## App icon

`Resources/AppIcon.icns` (prebuilt, copied by `scripts/build-app.sh`), `Resources/AppIcon.png`
(1024 px), SVG masters and generator in `packaging/icon/`. 16 and 32 px use simplified artwork.

## Riskiest changes if something misbehaves

1. `NavigationPane.swift`: rows no longer observe the model. If a sidebar row ever looks stale,
   the value it depends on is missing from `NavigationTreeContext`.
2. `DetailsTable` / `IconGrid` selection sync guard: if list selection ever disagrees with the
   status bar, remove the `selectionRevision` condition in `sync()`.
3. `IconRasterizer`: if Details row icons look wrong, switch `listIcon(for:)` back to `icon(for:)`.

## Not changed (noted)

- Name sorting still uses `localizedStandardCompare` per comparison.
- The model is still one large `ObservableObject`; splitting it further is the next step if
  profiling (Instruments › SwiftUI) shows remaining body churn.

---

# Performance pass — what changed and why

Not compiled here (no macOS/Swift toolchain in this environment). All files pass a Swift
syntax parse; run `swift build && swift test` first.

## Biggest wins

| Problem (before) | Fix |
|---|---|
| Opening any folder started a recursive crawl (depth 4) of **every** subfolder, again on every FSEvents reload and app activation. Unbounded disk I/O, CPU, and an index that never shrank. | `FileIndexWorker` no longer crawls on load; it only records the listing it was given. Recursive work happens only for folder stats someone asked for, and for search. |
| Every Details cell (5 per row) built its tooltip on every reload/scroll. For folders that did a **synchronous directory scan on the main thread** (up to 40 ms + listing time) and spawned a depth-6 crawl. | Tooltips are lazy (`LazyToolTip`, an `NSViewToolTipOwner`): text is built on hover only. `folderStats(for:)` never touches the disk on the caller's thread. Visible folder rows prefetch stats in the background. |
| Background crawls ran as `Task.detached` on Swift's cooperative pool, blocking its threads with disk I/O and starving user-initiated work. Many ran at once. | One serial utility queue, newest request first, backlog capped at 24, each crawl capped at depth 6 / 3 s. |
| FSEvents streams are recursive: watching `~` reloaded the list on every write under `~/Library`. | `DirectoryWatcher` only reacts to the folder itself and its direct children (handles `/private`, firmlink and case differences), debounces 250 ms with a 1 s ceiling. |
| `queue.sync` per file inside crawls; search scanned the whole index while holding the lock, blocking the main thread. | `NSLock` held only for dictionary updates (one per directory); name matching happens outside the lock. |

## Also fixed along the way

- **Search correctness:** `hasPrefix(root)` matched sibling folders (`/a/foo` vs `/a/foobar`); results depended on whether a background crawl had finished. The index now answers only for subtrees it fully indexed in the last 60 s; otherwise disk is scanned.
- **Index memory:** capped at 100k entries; dead maps (`pathsByExtension`, `pathsByDirectory`) removed; deleted/renamed entries are pruned when a folder is re-listed, and their ancestors' stats invalidated.
- **Watcher crash risk:** `deinit` used a `[weak self]` async hop, which is always nil in deinit, so the stream (holding an unretained `self`) was never stopped.
- **Compile blocker:** the old search fallback mutated captured `var`s inside a `@Sendable` closure.
- **Progress:** `ProgressThrottle` (shared by copy/move and compress) caps main-actor hops to ~20/s; previously 2 per file.
- **Process output:** lines are split on bytes, so a UTF-8 character split across reads no longer drops the whole chunk; streamed stdout is no longer buffered in memory; a failed launch no longer leaks a blocked reader thread.
- **Model:** `indexByPath` makes `selectedItems`, `item(at:)`, type-ahead and selection pruning O(selection) instead of O(folder) (StatusBar, CommandBar and PreviewPane call these on every render). Re-sorting folders over 2,000 items runs off the main thread; a load that finishes after a sort change is re-laid-out with the current settings.
- **Ordering:** start-of-day computed once per grouping pass instead of per item; static `URLResourceKey` sets and copy-name regex instead of rebuilding per call.
- **DRY:** one `FileSystemService.walk` used by both searches; `FileIndexEntry` (a copy of `FileItem`) removed; tooltip/MIME code moved to `UI/FileList/FileTooltips.swift`.

## Behaviour changes to be aware of

- Folder tooltips show `+` after size/count when the scan hit its depth/time limit.
- Search no longer descends into `.app` bundles (they still match by name).
- `ProcessRunner.runStreaming` returns empty `stdout` when a line handler is given.

## Not changed (noted)

- `tar -v` (tar.gz / 7z) writes its file list to **stderr**, so compress progress only advances for zip. Pre-existing.
- `localizedStandardCompare` still dominates name sorting of very large folders (now off the main thread).
