# Third-party notices

File Explorer (native) has **no third-party runtime dependencies**. It is written in Swift and uses only
Apple system frameworks and libraries that ship with macOS: SwiftUI, AppKit, QuickLookThumbnailing, Foundation,
UniformTypeIdentifiers, Compression, CommonCrypto and libz.

The archive readers in `Sources/FileExplorer/Archive/` (ZIP, TAR, gzip framing, 7z with LZMA/LZMA2 and its
filters, ISO 9660 / UDF, RAR 5) are original Swift code written for this project from the published format
descriptions. No source from 7-Zip, the LZMA SDK, libarchive, UnRAR or any other project is included, so
there is nothing to attribute and no package to scan for CVEs. The RAR reader only decompresses; it cannot
create RAR archives.

The earlier Electron build bundled Electron, Chromium, Node.js, React and Zustand; none of them are part
of this version. The optional `analytics/` Cloudflare worker in this repository is a separate server-side
component and is not shipped inside the app.

The app icon sources in `build/` are part of this project and covered by the project LICENSE.
