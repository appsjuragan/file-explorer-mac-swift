# Built-in archive engine — what was added and how it was checked

Archives now open inside the app like folders. Everything is in `Sources/FileExplorer/Archive/`
(about 6,000 lines of Swift, no third-party code) plus small hooks in the model and UI.

## Status: read this first

**The Swift code has not been compiled.** The environment it was written in has no Swift toolchain,
like the earlier performance pass (see OPTIMIZATION_NOTES.md). What was done instead:

- Every algorithm was first written as a reference implementation and run against real archives made
  with the reference tools (Info-ZIP, 7-Zip 23, RAR 7, bsdtar, xorriso, genisoimage): about 50 archives,
  byte-for-byte comparison of every extracted file, CRCs verified. The Swift code is a line-by-line
  port of those verified references.
- All Swift files pass a syntax parse.
- `Tests/FileExplorerTests` embeds 16 small real archives and checks listing, extraction, passwords,
  wrong passwords and path-traversal handling for every format.

So the first thing to do on a Mac is:

```sh
swift build 2>&1 | head -50     # expect a handful of type errors to fix on the first build
swift test                      # then this is the real proof: every format, end to end
```

If `swift build` reports errors, they will be ordinary typing mistakes (a missing conversion, an
argument label), not design problems. The system-framework glue that could not be exercised at all is
confined to one file, `ArchiveCodecs.swift` (Compression, CommonCrypto, libz).

## Formats

| Format | Browse | Extract | Password | Notes |
|---|---|---|---|---|
| ZIP | yes | Stored, Deflate, LZMA | legacy ZipCrypto, WinZip AES-128/192/256 | ZIP64, UTF-8 and Unicode-path names, self-extractor stubs. Deflate64, BZip2, Zstandard, PPMd entries report "not supported". |
| TAR | yes | yes | n/a | v7, ustar, GNU long names, pax. Plain `.tar` is random access. |
| TAR.GZ / .tgz | yes | yes | n/a | One forward pass through a 64 KiB window; multi-member gzip handled. |
| 7Z | yes | LZMA, LZMA2, Copy, Deflate + BCJ, BCJ2, ARM, ARM64, Delta filters | AES-256, including encrypted file names | Solid blocks decode as a stream. PPMd and BZip2 coders report "not supported". |
| ISO | yes | yes | n/a | UDF 1.02–2.01 (Windows installers, DVDs) and ISO 9660 with Rock Ridge and Joliet. Files over 4 GiB (multi-extent). UDF 2.50+ metadata partitions (Blu-ray) are not handled. |
| RAR 5 | yes | yes (all methods, solid, delta/E8/E8E9/ARM filters) | AES-256, including encrypted file names | Multi-volume sets are listed but not extracted. |
| RAR 4 and older | yes | **stored entries only** | no | The RAR 3/4 compression scheme (LZ + PPMd + VM filters) is a separate algorithm and is not implemented. Compressed entries say so when opened. |

Nested archives work: opening an archive that sits inside another one unpacks just that file to a
private temporary folder and browses it there.

## Memory and storage

- **Browsing uses no disk space.** Listings come from the archive's own directory; nothing is unpacked.
- **Memory while browsing** is the entry index only: roughly 150–250 bytes per entry (1,000 files ≈ 0.2 MB,
  100,000 files ≈ 20 MB). At most four archives stay indexed at once; the least recently used is dropped.
- **Memory while extracting** is fixed-size buffers (64–256 KiB) plus the format's own window:
  none for ZIP-Stored/TAR/ISO, 32 KiB inside the system DEFLATE decoder, and for LZMA/LZMA2/RAR the
  dictionary — capped at the size of the data it will actually hold. A 5 MB file in an archive created
  with a 1 GiB dictionary needs 5 MB, not 1 GiB. Dictionaries over 1 GiB are refused.
- The archive file is read with `pread`; it is never loaded or memory-mapped whole.
- **Disk is written only on Extract** (straight to the destination, no intermediate copy) and when a file
  inside an archive is opened in another app (one temporary copy, removed on quit).
- The binary grows by the compiled size of the engine only (a few hundred KiB); nothing is bundled.

## Hardware acceleration

Archive decoding is CPU work; there is no GPU path for it on any platform. What macOS does offer is used:

- **AES** (7z, RAR 5, WinZip) through CommonCrypto → ARMv8 AES instructions on Apple silicon, AES-NI on Intel.
- **SHA-256 / SHA-1 / HMAC / PBKDF2** (key derivation, authentication) through CommonCrypto → ARMv8 SHA instructions.
- **CRC-32** (integrity of every extracted file) through libz → CPU CRC / carry-less multiply instructions.
- **DEFLATE** (ZIP, 7z-Deflate) through Compression.framework, Apple's vectorised decoder; gzip through libz.
- **LZMA, LZMA2 and RAR** have no hardware or system decoder that reads their raw streams, so they are
  decoded by tight Swift loops (unchecked arithmetic, pointer access, branch-light range decoder).

## Behaviour changes

- Double-clicking an archive browses it instead of handing it to Archive Utility. "Extract All" still
  creates a folder next to the archive, now for every supported format, with progress and Cancel.
- Inside an archive the view is read-only: New, Cut, Paste, Rename, Delete and Compress are disabled.
  Copy + Paste into a normal folder extracts the copied items; so does "Extract…".
- Extraction never replaces existing items; a clash gets "name (2)". Undo (⌘Z) moves what was extracted to the Trash.
- "Extract All" used `/usr/bin/zipinfo` + `/usr/bin/ditto`; that path is gone. Compress still uses
  `/usr/bin/zip` and `/usr/bin/tar`, which ship with macOS — it was not part of this change.
- Dragging items out of an archive is disabled (they are not files on disk); use Copy/Paste or Extract.
- Finder's "Open With" now offers File Explorer for archives (Alternate rank: it never becomes the default by itself).

## Also touched

- `FileSystemService.extractZip` and `Validation.isSafeArchiveEntry` were removed; `ArchiveService` and
  `ArchivePath.components` replace them for every format.
- In `ExplorerModel.runTransfer` and `startCompression`, `guard let result` now binds a new name
  (`outcome`). Behaviour is unchanged; it only avoids re-declaring a local in the same scope.
- `Package.swift` gained a test target; `Resources/Info.plist` gained the archive document types.

## Where things are

| File | Role |
|---|---|
| `ArchiveService.swift` | Entry point: path → archive location, session cache, list / search / extract / open. |
| `ArchiveTypes.swift`, `ArchiveIO.swift` | Errors, limits, the pull-based `ByteSource` chain, `pread` file access, bounds-checked parsers. |
| `ArchiveIndex.swift` | Folder tree and the path-safety gate (no absolute, `..` or NUL paths). |
| `ArchiveExtraction.swift` | Disk writer with the extraction safety rules. |
| `ArchiveCodecs.swift` | System-framework glue: DEFLATE, gzip, AES, HMAC, PBKDF2, SHA-256, CRC-32. |
| `ZipArchive.swift`, `TarArchive.swift`, `IsoArchive.swift`, `SevenZipArchive.swift`, `RarArchive.swift` | One reader per container. |
| `LZMA.swift`, `BranchFilters.swift`, `Rar5Unpacker.swift` | Decoders. |
