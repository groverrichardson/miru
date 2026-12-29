import SwiftUI

/// "Add to Collection…" on the TV, for the owner only (collections belong to the whole server).
/// Same choices as the phone's CollectionPicker: make a new one, or add to one in the same library.
struct TVCollectionPicker: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let item: PlexItem
    var onChanged: () -> Void = {}
    @State private var collections: [PlexItem] = []
    @State private var section: Int?
    @State private var loaded = false
    @State private var newName = ""
    @State private var working = false
    @State private var done: String?
    @State private var failed = false

    var body: some View {
        ZStack {
            TVGBackground()
            VStack(alignment: .leading, spacing: 40) {
                Text("Add \(item.title) to a collection")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 24) {
                    TextField("New collection name", text: $newName)
                        .onSubmit(create)
                        .frame(width: 900)
                    Button(action: create) { Label("Make It", systemImage: "plus.circle.fill") }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || working || section == nil)
                }
                .focusSection()
                Text("Collections").font(.headline).foregroundStyle(Marquee.dim)
                if loaded && collections.isEmpty {
                    Text("No collections in this library yet. Name one above.").font(.callout).foregroundStyle(.white.opacity(0.7))
                }
                if !loaded { ProgressView() }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 44) {
                        ForEach(collections) { collection in
                            VStack(alignment: .leading, spacing: 14) {
                                Button { add(to: collection) } label: { TVListTile(list: collection, width: 260) }
                                    .tvPickerFocus(kid: false)
                                    .disabled(working || collection.smart)
                                Text(collection.title)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .frame(width: 260, alignment: .leading)
                            }
                        }
                    }
                    .padding(.vertical, 30)
                }
                .scrollClipDisabled()
                .focusSection()
                Spacer()
            }
            .padding(TV.side)
            if let done {
                VStack(spacing: 20) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 110)).foregroundStyle(Marquee.gold)
                    Text(done).font(.title2.weight(.bold)).foregroundStyle(.white)
                }
                .padding(60)
                .background(RoundedRectangle(cornerRadius: 40, style: .continuous).fill(.black.opacity(0.7)))
                .transition(.scale.combined(with: .opacity))
            }
        }
        .alert("That didn't work", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The server didn't take the change. Try again in a moment.")
        }
        .task {
            // Shelf items don't always say which library they're from, so ask the server.
            var found = item.librarySectionID
            if found == nil { found = (try? await session.api.metadata(ratingKey: item.ratingKey))??.librarySectionID }
            section = found
            if let found {
                collections = ((try? await session.api.collections(section: String(found))) ?? [])
                    .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            }
            loaded = true
        }
    }

    private func add(to collection: PlexItem) {
        working = true
        Task {
            let ok = (try? await session.api.addToCollection(collection.ratingKey, ratingKey: item.ratingKey)) != nil
            finish(ok, message: "Added to \(collection.title)")
        }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !working, let section else { return }
        working = true
        Task {
            let ok = (try? await session.api.createCollection(title: name, section: section, type: item.isShow ? 2 : 1,
                                                              with: item.ratingKey)) != nil
            finish(ok, message: "Made \(name)")
        }
    }

    private func finish(_ ok: Bool, message: String) {
        working = false
        guard ok else { failed = true; return }
        onChanged()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { done = message }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            dismiss()
        }
    }
}
