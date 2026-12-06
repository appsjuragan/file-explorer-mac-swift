import SwiftUI

/// The mini browser's content: where am I, shortcuts, the folder's items, one action.
/// Mouse only by design: the panel never takes the keyboard away from the dialog it serves.
struct MiniBrowserView: View {
    @ObservedObject var model: MiniBrowserModel

    private static let cornerRadius: CGFloat = 12
    private static let rowHeight: CGFloat = 24

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            placesBar
            Divider()
            listing
            Divider()
            footer
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            .stroke(Color.primary.opacity(0.15)))
    }

    private var header: some View {
        HStack(spacing: 6) {
            iconButton("chevron.up", help: "Enclosing folder") { model.goUp() }
                .disabled(!model.canGoUp)
            Text(model.folderName)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
                .help(model.currentPath)
            Spacer(minLength: 4)
            iconButton("xmark", help: "Close") { model.close() }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private var placesBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.places) { place in
                    Button { model.navigate(to: place.path) } label: {
                        Label(place.name, systemImage: place.symbol)
                            .font(.system(size: 11))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.primary.opacity(place.path == model.currentPath ? 0.16 : 0.07),
                                        in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(place.path)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var listing: some View {
        if model.isLoading && model.items.isEmpty {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.items.isEmpty {
            Text(model.message ?? "This folder is empty.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.items) { item in row(item) }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func row(_ item: FileItem) -> some View {
        let isSelected = item.path == model.selectedPath
        // A Save dialog can only be sent to a folder; files are shown for orientation.
        let isDimmed = model.dialogKind == .save && !item.opensAsFolder
        return HStack(spacing: 6) {
            Image(nsImage: IconProvider.shared.listIcon(for: item))
                .resizable().frame(width: 16, height: 16)
            Text(item.name)
                .font(.system(size: 12))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if item.opensAsFolder {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .opacity(isDimmed ? 0.5 : 1)
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight)
        .background(isSelected ? Color.accentColor.opacity(0.25) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { model.select(item) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.activate(item) })
        // Dragging an item onto any Open or Save dialog takes the dialog there: works
        // even where the dialog cannot be steered for the user.
        .onDrag { NSItemProvider(object: URL(fileURLWithPath: item.path) as NSURL) }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let message = model.message, !model.items.isEmpty {
                Text(message).font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(PathUtils.basename(model.actionTarget))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Button(model.actionTitle) { model.performAction() }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
