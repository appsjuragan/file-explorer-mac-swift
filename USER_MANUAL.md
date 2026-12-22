# File Explorer for macOS: User Manual

File Explorer is a tabbed file manager for the Mac that follows the layout, menus and shortcuts
of Windows File Explorer. This manual describes the app as designed; the latest features
(archives, compress in place, Replace Finder with its mini browser and Finder switch, search index) had not yet been built and tested
on a Mac when it was written, so small details may differ.

## Contents

1. [Installing](#1-installing)
2. [First run](#2-first-run)
3. [The window](#3-the-window)
4. [Browsing](#4-browsing)
5. [Working with files](#5-working-with-files)
6. [Views, sorting and grouping](#6-views-sorting-and-grouping)
7. [Searching](#7-searching)
8. [Archives](#8-archives)
9. [Compress in place](#9-compress-in-place)
10. [Themes and icons](#10-themes-and-icons)
11. [Replacing Finder](#11-replacing-finder)
12. [Keyboard shortcuts](#12-keyboard-shortcuts)
13. [Privacy and permissions](#13-privacy-and-permissions)
14. [Troubleshooting](#14-troubleshooting)

---

## 1. Installing

**From the disk image:** open `File-Explorer-<version>.dmg` and drag **File Explorer** onto the
**Applications** shortcut. Keep the app in Applications; macOS may refuse to make it the default
file manager from anywhere else.

**From source:**

```sh
scripts/build-app.sh     # builds dist/File Explorer.app
scripts/build-dmg.sh     # builds the disk image as well
```

Requires macOS 13 or later. A build without a Developer ID is ad-hoc signed: it runs on the Mac
that built it, and other Macs show Gatekeeper's warning the first time.

## 2. First run

The first window shows a **Make File Explorer your file manager** panel with six choices:

| Choice | Default |
|---|---|
| Use File Explorer instead of Finder | On |
| Start at login and stay ready in the background | On |
| Show a mini browser beside Open and Save dialogs | On |
| Bring folders that Finder opens into File Explorer | On |
| Index my home folder for instant search | On |
| Quit Finder while File Explorer is running | Off |

Click **Apply** to accept, or **Not Now** to skip. Nothing changes until you apply, and you can
reopen the panel any time from **File Explorer › Replace Finder…**. See
[section 11](#11-replacing-finder) for what each choice does.

After **Apply**, the panel turns to a **permissions page**. It lists each macOS permission your
choices need, brings up the system prompts one after another, and opens System Settings on the
first switch that is still off. Each line ticks itself as soon as its switch is on; click
**Done** when you are finished. macOS grants permissions one at a time and only by your own
hand, so this page is the shortest route there is.

macOS may ask for access to Desktop, Documents, Downloads and external drives the first time
the app reads them.

## 3. The window

From top to bottom:

- **Tab strip.** One tab per folder. It doubles as the title bar: drag an empty part to move
  the window, double-click to zoom.
- **Command bar.** New, Cut, Copy, Paste, Rename, Share, Delete, Sort, View and a **More** menu.
- **Address bar.** Back, forward and up buttons, the path as clickable segments, and the search field.
- **Navigation pane** (left). Quick access, your own categories, This PC (drives and cloud
  folders), each with an expandable folder tree.
- **File list** (centre). Details table or icon grid.
- **Preview pane** (right, optional). A preview and details of the selected item.
- **Status bar.** Item count, selection count and size, and buttons for Details and Large icons.

Drag the thin dividers to resize the navigation and preview panes.

## 4. Browsing

- **Open a folder:** double-click it, or press Return.
- **Go back, forward, up:** the arrow buttons in the address bar.
- **Jump to a parent:** click any segment of the path.
- **Type a path:** click the empty part of the address bar, type (`~` works), press Return.
- **Home:** shows recent items and your usual folders.

**Tabs**

- New tab: ⌘T. Close tab: ⌘W. New window: ⌘N. Drag a tab outside the window to pop it out into a new window.
- Right-click a folder › **Open in new tab**.
- With **Restore Previous Session** on (File Explorer menu), tabs come back at the next launch.

**Navigation pane**

- Click the arrow beside a folder to expand it in place.
- Right-click a folder › **Pin to Quick access** to keep it at the top.
- **New category** creates your own group; drag folders onto its title to add them. Right-click
  the title to rename or delete it.

## 5. Working with files

| To | Do this |
|---|---|
| Select several items | ⌘-click, Shift-click, or ⌘A for all |
| Copy, cut, paste | ⌘C, ⌘X, ⌘V |
| Rename | F2, or the pencil button; Return to confirm, Esc to cancel |
| Delete | Delete key or the trash button. Items go to the Trash. |
| Undo | Edit › Undo (copy, move, rename, delete) |
| New folder | ⇧⌘N |
| New text document | New menu in the command bar |
| Open with another app | Right-click › Open with… |
| View raw bytes (hex) | Right-click a file › View Hex (includes search) |
| Share | The share button in the command bar |
| Copy the path | Right-click › Copy as path |
| Open in Terminal | ⌥⌘T, or right-click › Open in Terminal |
| See details | ⌘I, or right-click › Properties |

**Drag and drop** works between tabs, windows, Finder and the navigation pane. On the same
drive a drag moves; to another drive it copies. Hold ⌥ to copy instead of move.

When a file with the same name already exists, a dialog asks whether to replace, keep both or
skip. A replaced file goes to the Trash.

A progress card with a **Cancel** button appears at the bottom right during long operations.

### Trash (Recycle Bin)

Trash behaves like the Windows Explorer Recycle Bin while keeping `~/.Trash` compatible with Finder and the Dock:

- **Original names:** Items display their original filenames instead of macOS's timestamped collision suffixes
  (read from `.DS_Store` `ptbN`/`ptbL` records and a local fallback metadata store for items deleted from File Explorer).
- **Columns:** In Details view, Trash shows **Name**, **Original location**, **Date deleted**, **Date modified**,
  **Type**, and **Size**. You can sort by **Original location** or **Date deleted** from the column header or **Sort** menu.
- **Restore:** Select one or more items and click **Restore** in the command bar or context menu (or right-click empty
  space › **Restore all items**). Missing original parent folders are recreated automatically; if an item with the same
  name already exists, the restored item gets a unique name instead of overwriting it.
- **Delete permanently / Empty Trash:** Available from the command bar and context menus (⇧⌘⌫ empties the Trash).
  Confirmation dialogs display the item's original name.
- **Copying or dragging out:** Moving or copying an item from Trash to another folder uses its original filename.
- The **Details pane**, **Properties** dialog, and tooltips also show **Original location** and **Date deleted**.

## 6. Views, sorting and grouping

- **View** menu in the command bar: Details, List, Small, Tiles, Medium, Large and Extra large icons.
- **Gallery** (View menu) turns the folder into a photo wall of its pictures, videos and audio files, and
  nothing else. Pictures keep their shape; hover over one to see its name. Audio files show their
  cover art. Subfolders and other files are hidden, not removed; pick any other view to see them again.
  Like the other views it is remembered per folder. On Home, open a folder first.
- **Full-window media viewer:** In **Gallery** and in all icon/thumbnail modes (**Extra large**, **Large**,
  **Medium**, and **Small** icons), **double-click** a picture, video, or audio file (or press Return) to
  view it over the whole window instead of launching an external app. Other media files in the folder appear
  in a filmstrip below (folders and non-media files are skipped): ← and → move through them, a click in the
  strip jumps to a file, and Esc closes. To open a file in another app, right-click it and choose **Open with…**.
- **Sort** menu: by name, date modified, type or size, ascending or descending. In Details view
  you can also click a column header.
- **Group by** collects items under headings (for example by type or date).
- **Show hidden items** reveals dot-files and hidden folders.
- **Preview pane** and **Navigation pane** can be switched on and off from the View menu.

In Details view, drag a column edge to resize it. Widths are remembered.

## 7. Searching

Type in the search field and press Return. The search covers the current folder and everything
inside it. Clear the field to return to the folder.

In search results, right-click an item › **Go to path** opens the folder that holds it.

If you switched on the home-folder index, searches inside your home folder answer almost
instantly. The index:

- holds file names in memory only, never on disk;
- leaves out hidden items, `~/Library`, the insides of apps and libraries, and build folders;
- is brought up to date when you search. macOS tells it which folders changed, so only those are
  read again.

Several words may be typed in any order, and `.pdf` or `ext:pdf` finds files of one type.

Searches the index cannot answer (other drives, hidden items shown, size filters, accented
letters in the query) use the regular disk search, which is slower but complete.

## 8. Archives

ZIP, 7Z, RAR, TAR, TAR.GZ and ISO files **open like folders**: double-click one and browse it
in the same window. No other app is started.

- **Password-protected archives** ask for the password once per session. The password is kept
  in memory only.
- **Extract:** right-click › **Extract…**, or **Extract all…** on empty space, then choose a
  destination. You can also copy items inside an archive and paste them into a normal folder.
- **Open a file inside an archive:** double-click it; it is unpacked to a temporary location and opened.
- Archives are **read-only**. To change the contents, extract them first.
- **Create an archive:** select items, right-click › **Compress…**, and choose a format.

Limit: old-format RAR (RAR4) archives can be listed, but only their uncompressed entries can be
extracted.

## 9. Compress in place

This is the Mac counterpart of "Compress contents to save disk space" in Windows. Files keep
their names, open in every app as before, and simply take less room on disk.

- **Compress:** select files or folders, right-click › **Compress in place**, confirm.
- **Undo it:** right-click › **Decompress in place**.
- Both are also in the **File** menu and the command bar's **More** menu.

A folder is compressed with everything inside it. When it finishes, a message shows how many
files were compressed and how much space was saved.

**Name colors**

| Color | Meaning |
|---|---|
| Navy | Stored compressed: a compressed file, a folder you compressed with the app, or an entry inside a compressing archive (ZIP, 7Z, RAR, TAR.GZ) |
| Teal | An archive entry that is password-protected |

In dark mode lighter tints of the same colors are used.

**Good to know**

- Each file is replaced only after its compressed copy has been read back and matched against
  the original. If anything is in doubt the file is left as it was.
- Files that would not shrink (photos, video, archives) are skipped automatically, as are
  hard-linked files, files in iCloud Drive and other cloud-sync folders, protected system
  files and files of 4 GB or more. These count as "left as is", not as errors.
- Files added to a compressed folder later are **not** compressed automatically. Run the
  command again; files already compressed are skipped quickly.
- An app that saves over a compressed file usually stores it uncompressed again.
- It works on Mac-formatted drives (APFS, Mac OS Extended), not on ExFAT, FAT or network shares.

## 10. Themes and icons

All of these are in the command bar's menus:

- **Theme:** Standard (macOS), Windows XP, Windows 7, Windows 10, Windows 11, GNOME.
- **Appearance:** System, Light or Dark.
- **Transparency:** Automatic, Off, Low, Medium or High (for themes that support glass).
- **Icons:** Windows, Windows XP, Mac, Ubuntu, or **Custom**.

**Custom icons:** choose **Custom**, pick a folder, and put SVG files in it named after what
they replace: `folder.svg`, `folder_open.svg`, `drive.svg`, `pdf.svg`, `image.svg`, `code.svg`,
`file.svg` and so on. A file named after an extension (`rust.svg`) applies to that extension.
The folder contains a README with the full list. Files over 1 MB are ignored.

## 11. Replacing Finder

Open **File Explorer › Replace Finder…**. Untick an option and click **Apply** to undo it.

**Use File Explorer instead of Finder.** "Show in Finder" in other apps, and folders you open,
come to File Explorer. Apps notice the change when they next start; log out and in to apply it
everywhere. A few apps always talk to Finder directly; the option "Bring folders that Finder
opens into File Explorer" covers those.

**Start at login and stay ready in the background.** The app starts hidden when you log in and
keeps running after its last window closes, so windows open instantly. Click its Dock icon for a
window. You can also manage this in System Settings › General › Login Items.

**Show a mini browser beside Open and Save dialogs.** Whenever any app shows an Open or Save
dialog, a small File Explorer window stands next to it. It starts in the folder you have open in
File Explorer and offers your pinned folders as shortcuts.

- Click an item to select it, double-click a folder to go into it.
- **Go Here** sends the dialog to the folder on show, or to the selected item. In an Open
  dialog, double-clicking a file does the same. A Save dialog keeps the name you typed.
- You can also drag any item from the mini browser onto the dialog.
- Opening or saving is always your own click in the dialog; File Explorer never confirms it.

The mini browser needs the **Accessibility** permission and "stay ready in the background". It is
mouse-only on purpose, so the dialog keeps the keyboard. **Mini Browser** in the menu bar menu
opens it on its own as a quick way to a folder.

**Bring folders that Finder opens into File Explorer.** When Finder opens a folder window by
itself (an app that talks to Finder directly, a folder opened from the Dock or the desktop, the
Finder icon in the Dock), File Explorer shows that folder and closes the Finder window. Finder
windows that were already open, the Trash, and windows such as Recents or AirDrop stay in
Finder. Needs permission to control Finder (Privacy & Security › Automation).

**Index my home folder for instant search.** See [section 7](#7-searching).

**Quit Finder while File Explorer is running.** Finder is asked to quit when the app starts and
is started again when the app quits or when you switch back to Finder.

### Switching back to Finder

While something is taken over, a **folder icon** sits in the menu bar. Its menu has
**Switch to Finder**: every choice above is suspended at once and Finder is your file manager
again. **Switch to File Explorer** restores exactly the same choices. The same switch is under
**File Explorer › Switch Between File Explorer and Finder** (⌃⌥⌘F).

- A filled icon means File Explorer answers; an outlined icon means Finder does.
- Switching to Finder is immediate: requests that still reach File Explorer from apps that
  have not restarted are handed on to Finder. A folder you drop on File Explorer's Dock icon,
  or open with it from Finder, still opens in File Explorer.
- Switching to File Explorer reaches each app when it next starts.

### Permissions

**Replace Finder… › Permissions…** shows the permissions page again at any time.

| Permission | Used for | Needed |
|---|---|---|
| Accessibility ("Device Control and Data Access" on macOS 27) | Mini browser beside dialogs | For that option |
| Automation: Finder | Bringing Finder's folder windows into File Explorer | For that option |
| Full Disk Access | Showing every folder without repeated prompts | Optional |
| Open at Login | Starting at login | For that option |

**What macOS does not allow**

- Open and Save dialogs belong to macOS and cannot be replaced; the mini browser stands beside them.
- The Trash in the Dock opens in Finder.
- Desktop icons are drawn by Finder; they disappear while Finder is quit.
- Finder cannot be removed. macOS starts it again whenever something needs it.
- Everything applies to your own login session only. Other users of the Mac are not affected,
  and while another user's session is on screen File Explorer does nothing.

Inside File Explorer, **Show in Finder** still opens Finder itself.

## 12. Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘T / ⌘W | New tab / close tab |
| ⌘N | New window |
| ⇧⌘N | New folder |
| ⌘O | Open |
| Return | Open the selected item |
| F2 | Rename |
| Delete | Move to Trash |
| ⌘C / ⌘X / ⌘V | Copy / cut / paste |
| ⌘A | Select all |
| ⌘R | Refresh |
| ⌘I | Properties |
| ⇧⌘E | Extract |
| ⌥⌘T | Open in Terminal |

## 13. Privacy and permissions

- The app is not sandboxed, because a file manager has to reach any folder. macOS still asks
  before it can read Desktop, Documents, Downloads, external and network drives.
- For system locations, grant **Full Disk Access** in System Settings › Privacy & Security.
  The app offers a shortcut when it meets a folder it may not read.
- With the **Accessibility** permission File Explorer looks at one thing in other apps: whether
  the window in front is a system Open or Save dialog, and where it is on screen. It reads no
  text from other apps. The only keys it ever presses are ⇧⌘G and Return, in such a dialog, to
  enter the path you picked.
- With the **Automation: Finder** permission it asks Finder which folders its windows show and
  closes the windows it takes over. Nothing else in Finder is touched.
- Archive passwords and the search index stay in memory. They are never written to disk.
- Settings (theme, pinned folders, recent items, open tabs) are stored in the app's preferences
  on this Mac only.

## 14. Troubleshooting

**A folder shows "permission denied".** Grant Full Disk Access (section 13) and click **Try again**.

**"Show in Finder" in another app still opens Finder.** Quit and reopen that app, or log out and
in. Make sure File Explorer is in the Applications folder and the option is ticked under
Replace Finder….

**No mini browser appears beside a dialog.** Allow File Explorer under Privacy & Security ›
Accessibility (Replace Finder… › Permissions…), keep "stay ready in the background" on, and check
that the menu bar switch is on File Explorer. It appears from the next app switch.

**I want Finder back for a while.** Click the folder icon in the menu bar and choose
**Switch to Finder**.

**The app does not start at login.** Check System Settings › General › Login Items; macOS may be
waiting for your approval there.

**My desktop icons are gone.** "Quit Finder while File Explorer is running" is on. Untick it
under Replace Finder… and apply, or click the Finder icon in the Dock.

**Compress in place says files were "left as is".** They could not shrink or cannot be rewritten
safely (see section 9). Nothing was changed in those files.

**Search does not find a new file.** The index refreshes when you search; the results update a
moment later. Files in hidden or excluded folders are found by the regular search once the
index has nothing for them.

**A hidden `.something.fe-rewrite` file appeared.** It is left over from a compression that was
interrupted. The original file next to it is intact; the leftover can be deleted.

**A RAR file lists but will not extract.** It is an old-format (RAR4) compressed archive, which
is not supported yet.
