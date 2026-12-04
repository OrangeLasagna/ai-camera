import SwiftUI

/// Alpha's album: your recent shots, each re-editable from the untouched original.
struct AlbumView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var items: [AlbumItem] = AlbumStore.shared.items
    @State private var editing: EditorSession?
    private let cols = [GridItem(.flexible(), spacing: 3), GridItem(.flexible(), spacing: 3), GridItem(.flexible(), spacing: 3)]

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty {
                    VStack(spacing: 12) {
                        AlphaAvatar(size: 64)
                        Text("No photos yet").font(.headline)
                        Text("Shots you take with Alpha appear here, and you can re-edit any of them.").font(.footnote)
                            .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(40)
                } else {
                    ScrollView {
                        LazyVGrid(columns: cols, spacing: 3) {
                            ForEach(items) { item in
                                Button { open(item) } label: { AlbumCell(item: item) }
                                    .contextMenu {
                                        Button("Re-edit", systemImage: "slider.horizontal.3") { open(item) }
                                        Button("Remove from album", systemImage: "trash", role: .destructive) {
                                            AlbumStore.shared.delete(item.id)
                                            items = AlbumStore.shared.items
                                            model.albumVersion += 1
                                        }
                                    }
                            }
                        }
                        .padding(3)
                        Text("Your last \(AlbumStore.limit) shots are kept here (\(AlbumStore.shared.sizeLabel)). Removing a photo here doesn't delete it from Photos.")
                            .font(.caption).foregroundStyle(.secondary).padding(16)
                    }
                }
            }
            .navigationTitle("Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $editing, onDismiss: { items = AlbumStore.shared.items }) { s in
            EditorView(model: model, session: s)
        }
    }

    private func open(_ item: AlbumItem) {
        editing = model.editorSession(for: item)
    }
}

struct AlbumCell: View {
    let item: AlbumItem
    var body: some View {
        Color.white.opacity(0.06)
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay {
                if let t = AlbumStore.shared.thumb(item) { Image(uiImage: t).resizable().scaledToFill() }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                Text(FilterLibrary.byId(item.filterId).name)
                    .font(.system(size: 9, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.5))).foregroundStyle(.white).padding(4)
            }
            .overlay(alignment: .topTrailing) {
                if item.retouch {
                    Image(systemName: "wand.and.stars").font(.system(size: 10, weight: .bold)).padding(4)
                        .background(Circle().fill(.black.opacity(0.5))).foregroundStyle(.pink).padding(4)
                }
            }
    }
}
