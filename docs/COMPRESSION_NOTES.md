# Compress in place (transparent compression)

Not compiled or run here (no macOS/Swift toolchain in this environment). The code passes a Swift
syntax parse and was reviewed by hand. **Run `swift test` before using it on real files**: the
tests in `TransparentCompressionTests` compress, read back and decompress real files, which is the
proof that this macOS accepts what the app writes.

## What it is

APFS and HFS+ can store a file compressed and decompress it on every read, so nothing else on the
system notices. macOS ships no user interface for it. This app writes the same on-disk format as
`ditto --hfsCompression` and afsctool, in-process (Swift + the system zlib), with no external tool:

- zlib, 64 KiB blocks
- small files: compressed bytes inside the `com.apple.decmpfs` attribute (type 3)
- larger files: in the resource fork with a block table (type 4), `UF_COMPRESSED` flag set

LZVN and LZFSE (types 7/8, 11/12) are not written: the marker for blocks that do not compress is not
documented for them, and it could not be tested here. zlib is the format every macOS since 10.6 reads.

Format reference: the afsctool source (read for the layout only; no code was copied).

## Where to find it

Right-click a file or folder > **Compress in place** / **Decompress in place**, also in the File menu
and the command bar's "More" menu. A confirmation is shown first. Progress and Cancel use the same
card as copy and extract.

## Colors

| Shown as | Meaning |
|---|---|
| Navy name | Stored compressed: a transparently compressed file, a folder compressed with this app, or an entry inside a ZIP / 7Z / RAR / TAR.GZ archive |
| Teal name | An archive entry that is compressed and password-protected |

In dark mode lighter tints of the same hues are used (navy on a dark list cannot be read).

Not colored: archive files themselves (`photos.zip` in a normal folder). Telling whether an archive
is password-protected means opening and parsing it, which would slow every folder listing.

A folder has no compressed state in macOS. The app marks folders it compressed with a small extended
attribute (`com.fileexplorer.compressed`) so they can be shown in navy; "Decompress in place" removes
it. Files added to such a folder later are **not** compressed automatically; run the command again
(files already compressed are skipped quickly).

## Safety model

The original file is never modified. For each file:

1. A hidden replacement is created next to it (exclusive, random name, never following links).
2. The compressed form is written to the replacement, then attributes, owner, permissions and flags.
3. The replacement is read back **through the file system** and compared byte for byte with the original.
4. It is flushed to disk; dates are applied; owner, permissions, dates, flags and attribute names are
   checked against the original; the original is checked to be the same, unchanged file.
5. Only then is it renamed over the original (atomic). Any failure before that deletes the replacement.

So a bug in the compressor, or a macOS that rejects the format, results in "failed" or "left as is",
not in a damaged file.

## Files that are left as they are

| Reason | Why |
|---|---|
| Does not shrink | A full 64 KiB block that zlib cannot shrink, or under 5 % gain after the first 256 KiB (photos, video, archives), or no disk blocks saved |
| Hard-linked | Replacing one name would split it from the others |
| Has a resource fork | The compressed data lives there |
| Has an access control list, or would inherit one | It could not be carried over exactly |
| Owner / attributes that cannot be reproduced | e.g. a file owned by another user |
| Immutable, restricted (SIP), append-only, cloud placeholder | Not ours to rewrite |
| In iCloud Drive or `~/Library/CloudStorage` | It would be uploaded again and the provider may undo it |
| 4 GiB or larger | Offsets in the format are 32-bit |
| Volume without transparent compression | ExFAT, FAT, network shares |

## Things to know

- Replacing a file gives it a **new file ID**. Its content, name, dates, permissions and attributes are
  kept; an app that has the file open keeps reading the old copy until it reopens it.
- `com.apple.provenance` and `com.apple.macl` are maintained by macOS and cannot always be written by
  an app. They are copied when possible; otherwise macOS sets them anew. A sandboxed app that had been
  granted access to a file may ask for it again.
- Folders keep their "Date modified" (it is put back after their files are replaced).
- An app that rewrites a compressed file (most editors on save) stores it uncompressed again.
- If the app is killed mid-operation, a hidden `.<random>.fe-rewrite` file may be left next to an
  untouched original; it can be deleted.

## Performance

- Listing: one extra system call per file, only on volumes that support compression, and none for
  files without extended attributes (that fact comes with the bulk listing for free).
- Compressing: up to 6 files in parallel, per-worker buffers reused for every file, about 1 MB of
  memory per worker regardless of file size, incompressible files abandoned after the first 256 KiB.
- The folder walk lists one folder at a time; memory does not grow with the size of the tree.
