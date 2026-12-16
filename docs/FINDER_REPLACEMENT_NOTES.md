# Replacing Finder

Not compiled or run here (no macOS/Swift toolchain in this environment). The code passes a Swift
syntax parse and was reviewed by hand; how macOS responds to each system call below has to be
confirmed on a Mac. Build the app (`scripts/build-app.sh` or `scripts/build-dmg.sh`), put it in
Applications, and work through "What to try on a Mac" at the end.

## What "replacing Finder" can and cannot mean

macOS has no setting for "use this app instead of Finder". What exists is a set of separate
routes by which a file manager is asked for, and each route has its own answer:

| Route | Can a third-party app take it? | How File Explorer does it |
|---|---|---|
| "Show in Finder" / "Reveal in Finder" through AppKit (most apps, `open -R`) | Yes | Per-user `NSFileViewer` preference. macOS then sends the request to File Explorer as an ordinary "open these items" event. |
| Opening a folder (`open <folder>`, links in apps) | Sometimes | Default app for folders (`NSWorkspace.setDefaultApplication`). Reported to fail on macOS 26; the Finder window takeover below covers it. |
| Apps that script Finder directly, the Finder icon in the Dock, folders opened from the Dock or desktop | Not directly | Finder opens the window; File Explorer notices the new window, shows the folder itself and closes Finder's (opt-in). |
| Open and Save dialogs | No | They belong to macOS and are drawn inside each app. File Explorer puts a mini browser beside them and steers them (opt-in). |
| Desktop icons, Trash in the Dock | No | Stay with Finder. |

Replacing the system dialogs themselves, or intercepting messages addressed to Finder, would
need code injected into other apps or into Finder, which means switching off System Integrity
Protection. That is not done here and should not be.

## The first-run panel

Shown once in the first window, and again from **File Explorer › Replace Finder…**. Nothing changes
until **Apply**, and unticking an option and applying undoes it.

| Option | What it does | How |
|---|---|---|
| Use File Explorer instead of Finder | "Show in Finder" in other apps and opened folders come here | `NSFileViewer` + default app for folders. Same mechanism ForkLift and Path Finder use. |
| Start at login and stay ready | Starts hidden at login; stays running after the last window closes | Login item via `SMAppService` (System Settings › General › Login Items). |
| Show a mini browser beside Open and Save dialogs | A small File Explorer window next to any app's file dialog | Accessibility API, see below. |
| Bring folders that Finder opens into File Explorer | Finder's own new folder windows are shown here instead | Apple events to Finder, see below. |
| Index my home folder | Instant search by name | In-memory index, see below. |
| Quit Finder while File Explorer runs (off by default) | Finder is asked to quit when the app starts and is started again when it quits | A normal quit request; no system file is changed. |

No administrator rights, helper tools or system files are involved; everything is a per-user setting.

## The switch back to Finder

`FinderTakeover` is the one place that knows whether File Explorer or Finder answers.

- **Menu bar:** a folder icon (filled = File Explorer, outlined = Finder) with
  **Switch to Finder** / **Switch to File Explorer**. Also **File Explorer › Switch Between File
  Explorer and Finder** (⌃⌥⌘F). The icon is only there while something is taken over.
- **Switch to Finder** suspends every option at once: the file viewer and folder settings go back
  to Finder, the mini browser and the Finder window takeover stop, and Finder is started again if
  it had been quit. The choices themselves are kept.
- **Switch to File Explorer** puts exactly those choices back.
- **Immediate in the Finder direction.** Apps read the file viewer setting when they start, so an
  app that is already running keeps sending "Show in Finder" to File Explorer. While switched to
  Finder, File Explorer hands those requests straight on to Finder. Requests the user made for
  File Explorer in particular (sent by Finder's "Open With" or the Dock) are still shown here.
- **In the File Explorer direction** the file viewer setting reaches each app at its next launch;
  the Finder window takeover works at once.

Safety details:

- A file another app names is only ever selected, never opened. A package (an app bundle) counts
  as a file for this purpose: handed to Finder as a folder, Finder would launch it.
- Paths from other apps are used only if they are absolute and exist.
- File Explorer's own "Show in Finder" always goes to Finder (its own copy of the file viewer
  setting is pinned to Finder at launch). If such a request ever comes straight back, it is
  recognised for two seconds and the folder is opened in Finder directly, so nothing can loop.

## Active user session only

- Every setting is a per-user preference; the login item is the user's own.
- The observers live in the app's own process, which runs in the user's login session.
- With fast user switching, macOS tells the app when its session leaves the screen. The mini
  browser and the Finder window takeover stop then and start again when the session is back.
- Other users of the Mac see no change.

## Mini browser beside Open and Save dialogs

macOS marks its own file dialogs for assistive apps with the identifiers `open-panel` and
`save-panel`, in every app, sandboxed or not. File Explorer uses that:

1. It watches the frontmost app only, through one Accessibility observer (focused window changed,
   window or sheet created). No polling.
2. When the window in front carries one of the two identifiers, a small floating panel is placed
   beside it (right if there is room, else left) and follows it when it moves.
3. **Go Here** sends the dialog to the chosen folder or file the way a person would: ⇧⌘G
   (Go to Folder), the path written into that sheet's field, Return.
4. When the dialog closes or another app comes forward, the panel goes away and frees its listing.

Design decisions:

- The panel never takes the keyboard and never activates File Explorer (a non-activating panel
  that cannot become the key window), so the dialog keeps focus. It is mouse-only for that reason.
- File Explorer never confirms a dialog. Open/Save stays the user's click, so nothing is opened
  or overwritten by a mis-click in the mini browser.
- Return is pressed only while the Go to Folder field of that very dialog still has the keyboard;
  if the user switched away in the meantime, nothing is pressed.
- Paths with control characters are refused (a line break would act as Return).
- Privacy: a window without one of the two identifiers is not looked into at all. No text is read
  from any app.
- Dragging an item from the mini browser onto a dialog also navigates it. That is a standard macOS
  behaviour and the fallback where steering does not work.
- Not attached to File Explorer's own dialogs.

Known limits: dialogs that are not the system's (some cross-platform and Adobe apps draw their own)
are not recognised; the Go to Folder sheet is visible for a moment during a jump.

## Bringing Finder's windows into File Explorer

Some requests never pass through the file viewer setting: apps that tell Finder directly to reveal
something, the Finder icon in the Dock, folders opened from the Dock or the desktop, and on some
macOS versions `open <folder>`. Finder cannot be told to pass these on, so File Explorer follows
Finder instead:

1. When Finder comes forward, and (with Accessibility) whenever Finder creates a window, File
   Explorer asks Finder for its folder windows: window number and folder, plus the single selected
   item of the front window.
2. Windows that were not there before are new. Each new folder window is shown in File Explorer
   (with the revealed item selected) and closed in Finder.
3. Windows that were open when the option was switched on stay where they are. So do the Trash,
   windows that show no folder (Recents, AirDrop, searches), and windows File Explorer itself asked
   Finder for ("Show in Finder", "Open Finder Window").

The two scripts sent to Finder are fixed text; the only value inserted is a window number Finder
itself reported. Finder is never messaged before the user has allowed it, and never launched by it.

Known limits: a new *tab* in an existing Finder window is not a new window and stays in Finder;
the Finder window is visible for a fraction of a second before it closes.

## Permissions page

After **Apply** the panel turns to a second page (also **Replace Finder… › Permissions…**):

| Permission | For | Prompt |
|---|---|---|
| Accessibility ("Device Control and Data Access" on macOS 27) | Mini browser; noticing Finder windows opened while Finder is in front | System prompt, then a switch in System Settings |
| Automation: Finder | Finder window takeover | System prompt with Allow |
| Full Disk Access (optional) | Every folder without repeated prompts | Switch in System Settings only |
| Open at Login | Login item | System Settings › Login Items when macOS wants approval |

**Request All** brings up each system prompt in turn and then opens System Settings on the first
switch that is still off. The page refreshes while it is on screen, so each line ticks itself as
soon as its switch is on. The first time, this happens by itself right after Apply.

macOS does not let any app grant a permission or grant several in one step; each is a separate
consent given by the user. What can be done is what this page does: ask for everything at once
and lead straight to each switch.

A build signed ad hoc gets a new identity with every build, so macOS forgets these permissions
each time the app is rebuilt. Sign with a Developer ID (or any stable identity) to keep them.

## What macOS does not allow

- **Open and Save dialogs** cannot be replaced, only accompanied.
- The **Trash in the Dock** opens in Finder.
- **Desktop icons** are drawn by Finder. With "Quit Finder" on they disappear until Finder runs again.
- Finder cannot be removed or permanently disabled; macOS starts it again when something needs it.
- Apps read the file-viewer setting when they start, so switching *to* File Explorer reaches each
  app at its next launch (log out and in to apply it everywhere).
- "Start at boot" is a login item: a file manager needs a user session, so it starts at login, not
  before it.

## Running as a background service

- Launched by the login item, the app hides itself; clicking its Dock icon shows a window.
- With no windows open it keeps only its settings, the search index and small icon caches.
  Thumbnails and list bitmaps are dropped when the last window closes and on memory pressure;
  under critical pressure the search index is dropped too and rebuilt by the next search.
- It does no periodic work: no timers, no polling. (The permissions page refreshes every 1.5 s
  while it is on screen, and only then.)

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

The entitlements file now carries `com.apple.security.automation.apple-events`; the hardened
runtime needs it before the app may ask Finder anything. `Info.plist` carries the matching
`NSAppleEventsUsageDescription`.

## What to try on a Mac

Nothing below has been run. Each line is one behaviour that depends on macOS itself.

1. `swift build` and `swift test` (19 new tests in `FinderTakeoverTests`).
2. First run: Apply, then the permissions page. Do the Accessibility and Finder prompts appear,
   does System Settings open, do the lines tick themselves?
3. TextEdit › Open and Save: does the mini browser appear beside the dialog, follow it, and does
   **Go Here** move the dialog? Try a sandboxed app (TextEdit, Pages) and a non-sandboxed one.
4. Click in the mini browser: does the dialog keep the keyboard?
5. "Show in Finder" from a browser's downloads list: does File Explorer show the file selected?
6. Menu bar › Switch to Finder, then the same "Show in Finder" without restarting the browser:
   does Finder show it? (This is the hand-on path, and the place where the pinned file viewer and
   the loop guard matter.)
7. With the Finder window takeover on: click the Finder icon in the Dock, open a folder from the
   desktop, run `osascript -e 'tell application "Finder" to reveal (path to documents folder)'`.
8. File Explorer › Show in Finder on a file: Finder should show it and the window should stay.
9. Fast user switching to another account and back.

## Sources

Behaviour described above that was taken from other projects' observations rather than from Apple
documentation (Apple documents none of it):

- Reveal requests arrive as open-document events: [better-finder PR 2](https://github.com/p1ratedev/better-finder/pull/2),
  [darling-cocotron PR 717](https://github.com/darlinghq/darling-cocotron/pull/717) (observed on macOS 26).
- Setting the default app for folders fails on macOS 26: better-finder PR 2.
- Some reveal requests stopped following `NSFileViewer` in macOS 26.4: [tinycast PR 1757](https://github.com/abue-ammar/tinycast/pull/1757).
- File dialogs carry `open-panel` / `save-panel`, also in sandboxed apps; Go to Folder field is
  `PathTextField`; `AXConfirm` alone does not navigate: [keybridge PR 196](https://github.com/lynnjeans/keybridge/pull/196),
  [DeeDock issue 433](https://github.com/benjamin-kraatz/DeeDock/issues/433) (macOS 27).
- Accessibility is labelled "Device Control and Data Access" on macOS 27: Default Folder X 6.3.1 release notes.
