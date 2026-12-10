import UIKit
import PhotosUI
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: EditorStore
    @State private var picks: [PhotosPickerItem] = []
    @State private var share: ShareFile?

    var body: some View {
        NavigationStack {
            Group {
                if store.items.isEmpty {
                    EmptyStateView(picks: $picks)
                } else {
                    editor
                }
            }
            .navigationTitle("Face Blur")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    PhotosPicker(selection: $picks, matching: .images, preferredItemEncoding: .current) {
                        Image(systemName: "plus")
                    }
                    .disabled(store.working)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    saveMenu
                }
            }
            .onChange(of: picks) { _, newValue in
                guard !newValue.isEmpty else { return }
                let list = newValue
                picks = []
                Task { await store.add(list) }
            }
            .sheet(item: $share) { file in
                ActivityView(items: [file.url])
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 12) {
            EditorCanvas()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 8) {
                if store.working { ProgressView().controlSize(.small) }
                Text(store.status ?? " ")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            if store.items.count > 1 {
                ThumbStrip()
            }
            ControlsView()
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private var saveMenu: some View {
        Menu {
            Button {
                Task { await store.saveCurrent() }
            } label: {
                Label("Save to Photos", systemImage: "square.and.arrow.down")
            }
            if store.items.count > 1 {
                Button {
                    Task { await store.saveAll() }
                } label: {
                    Label("Save All (\(store.items.count))", systemImage: "square.and.arrow.down.on.square")
                }
            }
            Button {
                Task {
                    if let url = await store.shareFile() { share = ShareFile(url: url) }
                }
            } label: {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive) {
                store.removeAll()
            } label: {
                Label("Close All Photos", systemImage: "xmark.circle")
            }
        } label: {
            Text("Save").bold()
        }
        .disabled(store.items.isEmpty || store.working)
    }
}

struct EmptyStateView: View {
    @Binding var picks: [PhotosPickerItem]

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.xmark")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.tint)
            Text("Blur faces in your photos")
                .font(.title2.bold())
            Text("Everything happens on this iPhone. Faces are found with Apple's on-device Vision, and nothing is uploaded.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            PhotosPicker(selection: $picks, matching: .images, preferredItemEncoding: .current) {
                Label("Choose Photos", systemImage: "photo.on.rectangle")
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            Spacer()
            Spacer()
        }
    }
}

struct ThumbStrip: View {
    @EnvironmentObject var store: EditorStore

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.items) { item in
                    Button {
                        store.select(item.id)
                    } label: {
                        Image(uiImage: item.thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(item.id == store.selectedID ? Color.accentColor : Color.clear, lineWidth: 2)
                            )
                            .overlay(alignment: .bottomLeading) {
                                Text("\(item.enabledCount)")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 5)
                                    .background(.black.opacity(0.7), in: Capsule())
                                    .padding(3)
                            }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            store.remove(item.id)
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .frame(height: 60)
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
