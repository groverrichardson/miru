import SwiftUI

/// Pick one of this profile's playlists to add a title to, or start a new one with it.
/// Kids get the big friendly look; the titles they can reach already passed their filters.
struct PlaylistPicker: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let item: PlexItem
    let kid: Bool
    var onChanged: () -> Void = {}

    @State private var playlists: [PlexItem] = []
    @State private var loaded = false
    @State private var newName = ""
    @State private var working = false
    @State private var done: String?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        // Kids say the name, or skip it and get "My Playlist 1".
                        if kid {
                            SpokenField(hint: "Say a name for it", text: $newName)
                        } else {
                            TextField("New playlist name", text: $newName)
                                .submitLabel(.done)
                                .onSubmit(create)
                        }
                        Button(action: create) {
                            Image(systemName: "plus.circle.fill").font(kid ? .system(size: 40) : .title2)
                        }
                        .buttonStyle(.borderless)
                        .disabled(kid ? !loaded || working : newName.trimmingCharacters(in: .whitespaces).isEmpty || working)
                        .accessibilityLabel("Make playlist")
                    }
                } header: {
                    Text("New Playlist")
                }
                Section {
                    if loaded && playlists.isEmpty {
                        Text("No playlists yet. Make one above.").foregroundStyle(.secondary)
                    }
                    ForEach(playlists) { playlist in
                        Button { add(to: playlist) } label: {
                            HStack(spacing: 12) {
                                PlexPicture(path: playlist.posterPath, width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                Text(playlist.title)
                                    .font(kid ? .kid(20, .semibold) : .body)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(ListTile.countText(playlist)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(working || playlist.smart)
                    }
                } header: {
                    Text(kid ? "My Playlists" : "Playlists")
                }
            }
            .overlay {
                if let done {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(kid ? Color.mint : Marquee.gold)
                        Text(done).font(kid ? .kid(22) : .headline).multilineTextAlignment(.center)
                    }
                    .padding(28)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.ultraThinMaterial))
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .navigationTitle("Add \(item.familyTitle)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .alert("That didn't work", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The server didn't take the change. Try again in a moment.")
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
        .task {
            playlists = ((try? await session.api.playlists()) ?? []).filter { ($0.playlistType == nil || $0.playlistType == "video") && !YouTubeApprovals.isInternal($0) }
            loaded = true
        }
    }

    private func add(to playlist: PlexItem) {
        working = true
        Task {
            let ok = await PlaylistEditor.add(item, to: playlist, session: session)
            finish(ok, message: "Added to \(playlist.title)")
        }
    }

    private func create() {
        var name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if kid && name.isEmpty { name = PlaylistEditor.freshName(taken: playlists.map(\.title)) }
        guard !name.isEmpty, !working else { return }
        working = true
        Task {
            let ok = await PlaylistEditor.create(named: name, with: item, session: session)
            finish(ok, message: "Made \(name)")
        }
    }

    private func finish(_ ok: Bool, message: String) {
        working = false
        guard ok else { failed = true; return }
        onChanged()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { done = message }
        Task {
            try? await Task.sleep(for: .seconds(0.9))
            dismiss()
        }
    }
}

/// Shown while a collection or playlist is lined up to play.
struct PreparingOverlay: View {
    let kid: Bool

    var body: some View {
        MiruLoading(words: kid ? "Getting it ready…" : "Lining it up…", backdrop: .dim, font: kid ? .kid(22) : .headline)
    }
}

/// Pick one of the library's collections to add a movie or show to, or start a new one with it.
/// Only the server owner sees this, since collections are shared by everyone.
struct CollectionPicker: View {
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
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        TextField("New collection name", text: $newName)
                            .submitLabel(.done)
                            .onSubmit(create)
                        Button(action: create) {
                            Image(systemName: "plus.circle.fill").font(.title2)
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || working || section == nil)
                        .accessibilityLabel("Make collection")
                    }
                } header: {
                    Text("New Collection")
                }
                Section {
                    if loaded && collections.isEmpty {
                        Text("No collections in this library yet. Make one above.").foregroundStyle(.secondary)
                    }
                    ForEach(collections) { collection in
                        Button { add(to: collection) } label: {
                            HStack(spacing: 12) {
                                PlexPicture(path: collection.posterPath, width: 48, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                Text(collection.title).foregroundStyle(.primary)
                                Spacer()
                                Text(ListTile.countText(collection)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(working || collection.smart)
                    }
                } header: {
                    Text("Collections")
                }
            }
            .overlay {
                if !loaded { ProgressView() }
                if let done {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(Marquee.gold)
                        Text(done).font(.headline).multilineTextAlignment(.center)
                    }
                    .padding(28)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.ultraThinMaterial))
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .navigationTitle("Add \(item.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .alert("That didn't work", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The server didn't take the change. Try again in a moment.")
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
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
            try? await Task.sleep(for: .seconds(0.9))
            dismiss()
        }
    }
}
