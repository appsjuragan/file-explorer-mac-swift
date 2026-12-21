import SwiftUI
import AppKit

struct HexViewerTarget: Identifiable {
    let id: String
}

/// Modal hex viewer with search by HEX bytes, Bystring, Regex, and typed numeric Value.
struct HexViewerSheet: View {
    let path: String
    @Environment(\.dismiss) private var dismiss

    @State private var data = Data()
    @State private var totalFileSize: Int64 = 0
    @State private var isTruncated = false
    @State private var isLoading = true
    @State private var loadError: String?

    @State private var searchMode: HexSearchMode = .hex
    @State private var query = ""
    @State private var caseSensitive = false
    @State private var valueType: HexValueType = .uint32
    @State private var endianness: HexEndianness = .little

    @State private var matches: [HexMatch] = []
    @State private var currentMatchIndex = 0
    @State private var searchError: String?
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?

    private let bytesPerRow = 16
    private static let maxBytesToLoad = 16 * 1024 * 1024 // 16 MB

    private var fileName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private var rowCount: Int {
        (data.count + bytesPerRow - 1) / bytesPerRow
    }

    private var currentMatch: HexMatch? {
        guard !matches.isEmpty, currentMatchIndex >= 0, currentMatchIndex < matches.count else {
            return nil
        }
        return matches[currentMatchIndex]
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            searchToolbar
            Divider()
            contentArea
            Divider()
            footer
        }
        .frame(minWidth: 780, idealWidth: 900, minHeight: 520, idealHeight: 620)
        .task { await loadFile() }
        .onDisappear { searchTask?.cancel() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "number")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Hex Viewer — \(fileName)")
                    .font(.headline)
                    .lineLimit(1)
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Search Toolbar

    private var searchToolbar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Mode", selection: $searchMode) {
                    ForEach(HexSearchMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                .onChange(of: searchMode) { _ in runSearch() }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(searchMode.placeholder, text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit {
                            if matches.isEmpty {
                                runSearch()
                            } else {
                                nextMatch()
                            }
                        }
                        .onChange(of: query) { _ in runSearch() }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            runSearch()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .textBackgroundColor))
                .cornerRadius(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 1))

                Button {
                    runSearch()
                } label: {
                    Text("Find")
                }
                .disabled(isLoading || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                HStack(spacing: 2) {
                    Button(action: previousMatch) {
                        Image(systemName: "chevron.up")
                    }
                    .disabled(matches.isEmpty)
                    .help("Previous match")

                    Button(action: nextMatch) {
                        Image(systemName: "chevron.down")
                    }
                    .disabled(matches.isEmpty)
                    .help("Next match")
                }
            }

            HStack(spacing: 12) {
                if searchMode == .byString || searchMode == .regex {
                    Toggle("Case sensitive", isOn: $caseSensitive)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .onChange(of: caseSensitive) { _ in runSearch() }
                } else if searchMode == .value {
                    Picker("Type", selection: $valueType) {
                        ForEach(HexValueType.allCases) { type in
                            Text(type.rawValue).tag(type)
                        }
                    }
                    .frame(width: 150)
                    .onChange(of: valueType) { _ in runSearch() }

                    Picker("Endian", selection: $endianness) {
                        ForEach(HexEndianness.allCases) { e in
                            Text(e.rawValue).tag(e)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 90)
                    .onChange(of: endianness) { _ in runSearch() }
                }

                Spacer()

                if isSearching {
                    ProgressView().scaleEffect(0.6)
                } else if let error = searchError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if matches.isEmpty {
                        Text("No matches")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        let suffix = matches.count >= 5000 ? "+" : ""
                        Text("\(currentMatchIndex + 1) / \(matches.count)\(suffix)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Hex Content

    private var contentArea: some View {
        Group {
            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading file…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = loadError {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(error)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if data.isEmpty {
                Text("Empty file (0 bytes)")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        columnHeader
                        Divider()
                        ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(0..<rowCount, id: \.self) { row in
                                    HexRowView(
                                        rowIndex: row,
                                        bytesPerRow: bytesPerRow,
                                        data: data,
                                        matches: matchesForRow(row),
                                        activeMatch: currentMatch
                                    )
                                    .id(row)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                        .background(Color(nsColor: .textBackgroundColor))
                        .onChange(of: currentMatchIndex) { _ in
                            scrollToCurrentMatch(proxy: proxy)
                        }
                        .onChange(of: matches) { _ in
                            scrollToCurrentMatch(proxy: proxy)
                        }
                    }
                }
            }
        }
    }

    private var columnHeader: some View {
        HStack(spacing: 16) {
            Text("Offset  ")
                .frame(width: 72, alignment: .leading)
            Text("00 01 02 03 04 05 06 07  08 09 0A 0B 0C 0D 0E 0F")
                .frame(width: 392, alignment: .leading)
            Text("ASCII")
                .frame(width: 140, alignment: .leading)
            Spacer()
        }
        .font(.system(size: 12, weight: .semibold, design: .monospaced))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text("Size: \(ByteCountFormatter.string(fromByteCount: totalFileSize, countStyle: .file)) (\(totalFileSize) bytes)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if isTruncated {
                Text("Showing first 16 MB")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer()
            if let match = currentMatch {
                Text(String(format: "Match offset: 0x%08X (%d), length: %d", match.offset, match.offset, match.length))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    private func loadFile() async {
        let targetPath = path
        let maxBytes = Self.maxBytesToLoad
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(Data, Int64, Bool), Error> in
            do {
                let url = URL(fileURLWithPath: targetPath)
                let attrs = try FileManager.default.attributesOfItem(atPath: targetPath)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let loaded = try handle.read(upToCount: maxBytes) ?? Data()
                let truncated = size > Int64(maxBytes)
                return .success((loaded, size, truncated))
            } catch {
                return .failure(error)
            }
        }.value

        await MainActor.run {
            isLoading = false
            switch result {
            case .success(let (loaded, size, truncated)):
                data = loaded
                totalFileSize = size
                isTruncated = truncated
            case .failure(let error):
                loadError = "Could not open file: \(error.localizedDescription)"
            }
        }
    }

    private func runSearch() {
        searchTask?.cancel()
        let snapshotData = data
        let snapshotQuery = query
        let snapshotMode = searchMode
        let snapshotCase = caseSensitive
        let snapshotType = valueType
        let snapshotEndian = endianness

        if snapshotQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            matches = []
            currentMatchIndex = 0
            searchError = nil
            isSearching = false
            return
        }

        isSearching = true
        searchError = nil

        searchTask = Task.detached(priority: .userInitiated) {
            let result = HexSearch.findMatches(
                in: snapshotData,
                query: snapshotQuery,
                mode: snapshotMode,
                caseSensitive: snapshotCase,
                valueType: snapshotType,
                endianness: snapshotEndian
            )
            if Task.isCancelled { return }
            await MainActor.run {
                isSearching = false
                switch result {
                case .success(let found):
                    matches = found
                    currentMatchIndex = 0
                    searchError = nil
                case .failure(let err):
                    matches = []
                    currentMatchIndex = 0
                    searchError = err.localizedDescription
                }
            }
        }
    }

    private func nextMatch() {
        guard !matches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex + 1) % matches.count
    }

    private func previousMatch() {
        guard !matches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex - 1 + matches.count) % matches.count
    }

    private func scrollToCurrentMatch(proxy: ScrollViewProxy) {
        guard let match = currentMatch else { return }
        let row = match.offset / bytesPerRow
        withAnimation(.easeInOut(duration: 0.15)) {
            proxy.scrollTo(row, anchor: .center)
        }
    }

    private func matchesForRow(_ row: Int) -> [HexMatch] {
        guard !matches.isEmpty else { return [] }
        let rowStart = row * bytesPerRow
        let rowEnd = rowStart + bytesPerRow
        // Binary search to first match whose endOffset > rowStart.
        var low = 0
        var high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].endOffset <= rowStart {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var result: [HexMatch] = []
        var idx = low
        while idx < matches.count && matches[idx].offset < rowEnd {
            result.append(matches[idx])
            idx += 1
        }
        return result
    }
}

private struct HexRowView: View {
    let rowIndex: Int
    let bytesPerRow: Int
    let data: Data
    let matches: [HexMatch]
    let activeMatch: HexMatch?

    var body: some View {
        let start = rowIndex * bytesPerRow
        let end = min(start + bytesPerRow, data.count)

        HStack(spacing: 16) {
            Text(String(format: "%08X", start))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)

            Text(buildHexAttributed(start: start, end: end))
                .frame(width: 392, alignment: .leading)

            Text(buildASCIIAttributed(start: start, end: end))
                .frame(width: 140, alignment: .leading)

            Spacer(minLength: 0)
        }
        .font(.system(size: 12, design: .monospaced))
        .textSelection(.enabled)
    }

    private func highlightState(for byteOffset: Int) -> Int {
        // 2 = active match, 1 = other match, 0 = none
        if let active = activeMatch, byteOffset >= active.offset && byteOffset < active.endOffset {
            return 2
        }
        for m in matches {
            if byteOffset >= m.offset && byteOffset < m.endOffset {
                return 1
            }
        }
        return 0
    }

    private func buildHexAttributed(start: Int, end: Int) -> AttributedString {
        var result = AttributedString()
        for i in 0..<bytesPerRow {
            if i == 8 {
                result.append(AttributedString(" "))
            }
            if i > 0 {
                result.append(AttributedString(" "))
            }
            let offset = start + i
            if offset < end {
                let byte = data[data.startIndex + offset]
                var chunk = AttributedString(String(format: "%02X", byte))
                let state = highlightState(for: offset)
                if state == 2 {
                    chunk.backgroundColor = Color.accentColor
                    chunk.foregroundColor = .white
                } else if state == 1 {
                    chunk.backgroundColor = Color.yellow.opacity(0.35)
                }
                result.append(chunk)
            } else {
                result.append(AttributedString("  "))
            }
        }
        return result
    }

    private func buildASCIIAttributed(start: Int, end: Int) -> AttributedString {
        var result = AttributedString()
        for offset in start..<end {
            let byte = data[data.startIndex + offset]
            let charStr: String
            if byte >= 0x20 && byte <= 0x7E {
                charStr = String(UnicodeScalar(byte))
            } else {
                charStr = "."
            }
            var chunk = AttributedString(charStr)
            let state = highlightState(for: offset)
            if state == 2 {
                chunk.backgroundColor = Color.accentColor
                chunk.foregroundColor = .white
            } else if state == 1 {
                chunk.backgroundColor = Color.yellow.opacity(0.35)
            }
            result.append(chunk)
        }
        return result
    }
}
