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
    @StateObject private var selection = HexSelectionController()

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
        .onAppear { selection.installKeyMonitor() }
        .onDisappear {
            searchTask?.cancel()
            selection.removeKeyMonitor()
        }
        .onChange(of: data) { newData in
            selection.data = newData
            selection.clear()
        }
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
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(0..<rowCount, id: \.self) { row in
                                    HexRowView(
                                        rowIndex: row,
                                        rowCount: rowCount,
                                        bytesPerRow: bytesPerRow,
                                        data: data,
                                        matches: matchesForRow(row),
                                        activeMatch: currentMatch,
                                        selection: selection
                                    )
                                    .id(row)
                                }
                            }
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contextMenu { rowContextMenu }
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
        HStack(spacing: HexColumnLayout.columnSpacing) {
            Text("Offset")
                .frame(width: HexColumnLayout.offsetWidth, alignment: .leading)
            Text(buildHexHeaderAttributed())
                .frame(width: HexColumnLayout.hexWidth, alignment: .leading)
            Text("ASCII")
                .frame(width: HexColumnLayout.asciiWidth, alignment: .leading)
            Spacer(minLength: 0)
        }
        .font(.system(size: HexColumnLayout.fontSize, weight: .semibold, design: .monospaced))
        .foregroundStyle(.secondary)
        .padding(.horizontal, HexColumnLayout.horizontalPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func buildHexHeaderAttributed() -> AttributedString {
        let hoveredCol = selection.hoveredOffset.map { $0 % bytesPerRow }
        var result = AttributedString()
        for i in 0..<bytesPerRow {
            if i == 8 {
                result.append(AttributedString(" "))
            }
            if i > 0 {
                result.append(AttributedString(" "))
            }
            var chunk = AttributedString(String(format: "%02X", i))
            if hoveredCol == i {
                chunk.backgroundColor = HexColumnLayout.hoverBackground
                chunk.foregroundColor = .accentColor
            } else if !i.isMultiple(of: 2) {
                chunk.backgroundColor = HexColumnLayout.alternateColumnBackground
                chunk.foregroundColor = HexColumnLayout.alternateHeaderColumnColor
            } else {
                chunk.foregroundColor = HexColumnLayout.evenHeaderColumnColor
            }
            result.append(chunk)
        }
        return result
    }

    @ViewBuilder
    private var rowContextMenu: some View {
        let hasSelection = selection.selectedRange != nil
        if selection.lastPane == .ascii {
            Button("Copy ASCII") { selection.copy(as: .ascii) }
                .disabled(!hasSelection)
            Button("Copy Hex") { selection.copy(as: .hex) }
                .disabled(!hasSelection)
        } else {
            Button("Copy Hex") { selection.copy(as: .hex) }
                .disabled(!hasSelection)
            Button("Copy ASCII") { selection.copy(as: .ascii) }
                .disabled(!hasSelection)
        }
        Divider()
        Button("Select All") { selection.selectAll() }
            .disabled(data.isEmpty)
        if hasSelection {
            Button("Clear Selection") { selection.clear() }
        }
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
            if let range = selection.selectedRange {
                let count = range.count
                let paneLabel = selection.lastPane == .hex ? "Hex" : "ASCII"
                Text(String(format: "Selected: 0x%08X–0x%08X (%d %@) · Copy: %@",
                            range.lowerBound, range.upperBound, count, count == 1 ? "byte" : "bytes", paneLabel))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else if let match = currentMatch {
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

private enum HexSelectionPane {
    case hex
    case ascii
}

@MainActor
private final class HexSelectionController: ObservableObject {
    @Published var anchor: Int?
    @Published var cursor: Int?
    @Published var lastPane: HexSelectionPane = .hex
    @Published var hoveredOffset: Int?

    var data = Data()
    private var isDragging = false
    private var keyMonitor: Any?

    var selectedRange: ClosedRange<Int>? {
        guard let anchor, let cursor, !data.isEmpty else { return nil }
        let maxIndex = data.count - 1
        let a = min(max(anchor, 0), maxIndex)
        let b = min(max(cursor, 0), maxIndex)
        return min(a, b)...max(a, b)
    }

    func updateDrag(byteOffset: Int, pane: HexSelectionPane) {
        guard !data.isEmpty else { return }
        let clamped = min(max(byteOffset, 0), data.count - 1)
        if !isDragging {
            isDragging = true
            anchor = clamped
            cursor = clamped
            lastPane = pane
        } else {
            cursor = clamped
        }
    }

    func endDrag(byteOffset: Int) {
        if !data.isEmpty {
            let clamped = min(max(byteOffset, 0), data.count - 1)
            cursor = clamped
        }
        isDragging = false
    }

    func selectAll() {
        guard !data.isEmpty else { return }
        anchor = 0
        cursor = data.count - 1
    }

    func clear() {
        anchor = nil
        cursor = nil
        hoveredOffset = nil
        isDragging = false
    }

    func copy(as pane: HexSelectionPane) {
        guard let range = selectedRange else { return }
        let text: String
        switch pane {
        case .hex:
            text = (range.lowerBound...range.upperBound)
                .map { String(format: "%02X", data[data.startIndex + $0]) }
                .joined(separator: " ")
        case .ascii:
            text = String((range.lowerBound...range.upperBound).map { offset -> Character in
                let byte = data[data.startIndex + offset]
                return (byte >= 0x20 && byte <= 0x7E) ? Character(UnicodeScalar(byte)) : "."
            })
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" else {
                return event
            }
            // Let standard copy handle text inside the search field.
            if NSApp.keyWindow?.firstResponder is NSTextView {
                return event
            }
            guard self.selectedRange != nil else { return event }
            self.copy(as: self.lastPane)
            return nil
        }
    }

    func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

private enum HexColumnLayout {
    static let fontSize: CGFloat = 12
    static let rowHeight: CGFloat = 19
    static let horizontalPadding: CGFloat = 12
    static let columnSpacing: CGFloat = 16
    static let offsetWidth: CGFloat = 72
    static let hexWidth: CGFloat = 392
    static let asciiWidth: CGFloat = 140
    static let alternateRowBackground = Color.primary.opacity(0.04)
    static let alternateColumnBackground = Color.accentColor.opacity(0.09)
    static let evenHeaderColumnColor = Color.secondary
    static let alternateHeaderColumnColor = Color.primary
    static let primarySelectionBackground = Color(nsColor: .selectedTextBackgroundColor)
    static let secondarySelectionBackground = Color(nsColor: .selectedTextBackgroundColor).opacity(0.45)
    static let hoverBackground = Color.accentColor.opacity(0.22)
    static let otherMatchBackground = Color.yellow.opacity(0.35)

    static let charWidth: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        return ("0" as NSString).size(withAttributes: [.font: font]).width
    }()

    static func byteOffset(
        at location: CGPoint,
        startRow: Int,
        rowCount: Int,
        bytesPerRow: Int,
        dataCount: Int,
        pane: HexSelectionPane
    ) -> Int {
        guard dataCount > 0, rowCount > 0 else { return 0 }
        let rowDelta = Int(floor(location.y / rowHeight))
        let targetRow = min(max(startRow + rowDelta, 0), rowCount - 1)
        let col: Int
        switch pane {
        case .hex:
            let charIndex = location.x / charWidth
            if charIndex < 24 {
                col = min(max(Int(floor((charIndex + 0.5) / 3.0)), 0), 7)
            } else {
                col = min(max(8 + Int(floor((charIndex - 24.5) / 3.0)), 8), bytesPerRow - 1)
            }
        case .ascii:
            col = min(max(Int(floor(location.x / charWidth)), 0), bytesPerRow - 1)
        }
        return min(max(targetRow * bytesPerRow + col, 0), dataCount - 1)
    }
}

private struct HexRowView: View {
    let rowIndex: Int
    let rowCount: Int
    let bytesPerRow: Int
    let data: Data
    let matches: [HexMatch]
    let activeMatch: HexMatch?
    @ObservedObject var selection: HexSelectionController

    var body: some View {
        let start = rowIndex * bytesPerRow
        let end = min(start + bytesPerRow, data.count)
        let rowHasHover = selection.hoveredOffset.map { $0 >= start && $0 < end } ?? false
        let rowHasSelection = selection.selectedRange.map { $0.overlaps(start..<end) } ?? false

        HStack(spacing: HexColumnLayout.columnSpacing) {
            Text(String(format: "%08X", start))
                .foregroundStyle(rowHasHover ? Color.accentColor : (rowHasSelection ? Color.primary : Color.secondary))
                .frame(width: HexColumnLayout.offsetWidth, alignment: .leading)

            Text(buildHexAttributed(start: start, end: end))
                .frame(width: HexColumnLayout.hexWidth, height: HexColumnLayout.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(dragGesture(for: .hex))
                .onContinuousHover { phase in
                    handleHover(phase, start: start, end: end, pane: .hex)
                }

            Text(buildASCIIAttributed(start: start, end: end))
                .frame(width: HexColumnLayout.asciiWidth, height: HexColumnLayout.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(dragGesture(for: .ascii))
                .onContinuousHover { phase in
                    handleHover(phase, start: start, end: end, pane: .ascii)
                }

            Spacer(minLength: 0)
        }
        .font(.system(size: HexColumnLayout.fontSize, design: .monospaced))
        .padding(.horizontal, HexColumnLayout.horizontalPadding)
        .frame(height: HexColumnLayout.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(rowIndex.isMultiple(of: 2) ? Color.clear : HexColumnLayout.alternateRowBackground)
    }

    private func handleHover(_ phase: HoverPhase, start: Int, end: Int, pane: HexSelectionPane) {
        switch phase {
        case .active(let location):
            let offset = HexColumnLayout.byteOffset(
                at: location,
                startRow: rowIndex,
                rowCount: rowCount,
                bytesPerRow: bytesPerRow,
                dataCount: data.count,
                pane: pane
            )
            let clamped = (offset >= start && offset < end) ? offset : nil
            if selection.hoveredOffset != clamped {
                selection.hoveredOffset = clamped
            }
        case .ended:
            if let current = selection.hoveredOffset, current >= start && current < end {
                selection.hoveredOffset = nil
            }
        }
    }

    private func dragGesture(for pane: HexSelectionPane) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let offset = HexColumnLayout.byteOffset(
                    at: value.location,
                    startRow: rowIndex,
                    rowCount: rowCount,
                    bytesPerRow: bytesPerRow,
                    dataCount: data.count,
                    pane: pane
                )
                selection.updateDrag(byteOffset: offset, pane: pane)
            }
            .onEnded { value in
                let offset = HexColumnLayout.byteOffset(
                    at: value.location,
                    startRow: rowIndex,
                    rowCount: rowCount,
                    bytesPerRow: bytesPerRow,
                    dataCount: data.count,
                    pane: pane
                )
                selection.endDrag(byteOffset: offset)
            }
    }

    private func isSelected(_ byteOffset: Int) -> Bool {
        guard let range = selection.selectedRange else { return false }
        return range.contains(byteOffset)
    }

    private func selectionColor(for pane: HexSelectionPane) -> Color {
        selection.lastPane == pane
            ? HexColumnLayout.primarySelectionBackground
            : HexColumnLayout.secondarySelectionBackground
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
        let selColor = selectionColor(for: .hex)
        for i in 0..<bytesPerRow {
            let offset = start + i
            let prevState = (i > 0 && offset < end) ? highlightState(for: offset - 1) : 0
            let state = (offset < end) ? highlightState(for: offset) : 0
            let bridgeColor: Color? = {
                guard i > 0 && offset < end else { return nil }
                if isSelected(offset - 1) && isSelected(offset) { return selColor }
                if !isSelected(offset - 1) && !isSelected(offset) {
                    if prevState == 2 && state == 2 { return Color.accentColor }
                    if prevState == 1 && state == 1 { return HexColumnLayout.otherMatchBackground }
                }
                return nil
            }()
            if i == 8 {
                var gap = AttributedString(" ")
                if let bridgeColor { gap.backgroundColor = bridgeColor }
                result.append(gap)
            }
            if i > 0 {
                var space = AttributedString(" ")
                if let bridgeColor { space.backgroundColor = bridgeColor }
                result.append(space)
            }
            if offset < end {
                let byte = data[data.startIndex + offset]
                var chunk = AttributedString(String(format: "%02X", byte))
                if isSelected(offset) {
                    chunk.backgroundColor = selColor
                } else if state == 2 {
                    chunk.backgroundColor = Color.accentColor
                    chunk.foregroundColor = .white
                } else if state == 1 {
                    chunk.backgroundColor = HexColumnLayout.otherMatchBackground
                } else if selection.hoveredOffset == offset {
                    chunk.backgroundColor = HexColumnLayout.hoverBackground
                } else if !i.isMultiple(of: 2) {
                    chunk.backgroundColor = HexColumnLayout.alternateColumnBackground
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
        let selColor = selectionColor(for: .ascii)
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
            if isSelected(offset) {
                chunk.backgroundColor = selColor
            } else if state == 2 {
                chunk.backgroundColor = Color.accentColor
                chunk.foregroundColor = .white
            } else if state == 1 {
                chunk.backgroundColor = HexColumnLayout.otherMatchBackground
            } else if selection.hoveredOffset == offset {
                chunk.backgroundColor = HexColumnLayout.hoverBackground
            }
            result.append(chunk)
        }
        return result
    }
}
