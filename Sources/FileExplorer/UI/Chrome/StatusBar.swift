import SwiftUI

/// Item count, selection summary, transient message, and the Details / Large-icons toggles.
struct StatusBar: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel

    private var summary: String {
        if model.isHome { return "" }
        let count = "\(model.items.count) item\(model.items.count == 1 ? "" : "s")"
        let total = model.isInArchive ? count + "   |   Read-only archive" : count
        let selected = model.selectionDigest
        guard !selected.items.isEmpty else { return total }
        let size = selected.fileCount == 0 ? "" : "  \(Formatting.bytes(selected.fileBytes))"
        return "\(total)   |   \(selected.items.count) selected\(size)"
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(model.statusMessage ?? summary).font(.system(size: 11)).foregroundStyle(Color.primary.opacity(0.75)).lineLimit(1)
            Spacer(minLength: 0)
            modeButton(.details)
            modeButton(.large)
        }
        .padding(.horizontal, 12)
        .frame(height: 24)
    }

    private func modeButton(_ mode: ViewMode) -> some View {
        Button { model.setViewMode(mode) } label: { Image(systemName: mode.symbol).font(.system(size: 12)) }
            .buttonStyle(.plain)
            .padding(3)
            .background(RoundedRectangle(cornerRadius: theme.capped(4)).fill(model.viewMode == mode ? theme.accent.opacity(0.25) : .clear))
            .help(mode.title)
            .disabled(model.isHome)
    }
}
