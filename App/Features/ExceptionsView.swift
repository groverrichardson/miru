import SwiftUI

/// Titles the kids may see past the age rule, in one place.
struct ExceptionsView: View {
    @Environment(AppModel.self) private var model
    @State private var titles: [KidExceptionTitle] = []
    @State private var api: PlexServerAPI?
    @State private var loaded = false
    @State private var failed = false
    @State private var saving: String?
    @State private var adding = false
    @State private var removing: KidExceptionTitle?
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                Button { adding = true } label: { Label("Add a title", systemImage: "plus.circle.fill") }
                    .disabled(!loaded)
            } footer: {
                Text("The kids can see these even though they're past the age rule.")
            }
            if loaded {
                Section {
                    if titles.isEmpty { Text("No exceptions yet.").foregroundStyle(.secondary) }
                    ForEach(titles) { title in row(title) }
                } footer: {
                    if !titles.isEmpty { Text("Tap a title to change who it's for or take it off the list. A blocked title stays hidden.") }
                }
            }
        }
        .navigationTitle("Exceptions")
        .overlay {
            if failed && !loaded {
                ContentUnavailableView("Can't reach the server", systemImage: "wifi.slash", description: Text("Pull down to try again."))
            } else if !loaded {
                MiruLoading()
            }
        }
        .task { await reload() }
        .refreshable { await reload() }
        .sheet(isPresented: $adding) {
            ExceptionPicker(already: Set(titles.map(\.id))) { item, audience in
                change(item, to: audience, had: titles.first { $0.id == item.ratingKey }?.labels ?? [])
            }
        }
        .alert("Remove \(removing?.item.title ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { title in
            Button("Remove", role: .destructive) { change(title.item, to: nil, had: title.labels) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The age rule decides again.")
        }
        .alert("That didn't save", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func row(_ title: KidExceptionTitle) -> some View {
        Menu {
            AudienceButtons(kids: model.kids) { change(title.item, to: $0, had: title.labels) }
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive) { removing = title }
        } label: {
            HStack(spacing: 14) {
                ExceptionCover(item: title.item, api: api)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name(title.item)).font(.headline).foregroundStyle(Color.primary)
                    Text(KidExceptionTitle.ageLine(score: TitleAgeStore.shared.entry(for: title.item)?.score, rating: title.item.contentRating))
                        .font(.subheadline).foregroundStyle(Color(.secondaryLabel))
                    Text(KidExceptionTitle.name(for: title.who, of: model.kids)).font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                    if !title.blockedFor.isEmpty {
                        Label(title.blockedFor.count == title.who.count ? "Blocked, so it stays hidden"
                              : "Blocked for \(title.blockedFor.map(\.title).joined(separator: ", "))", systemImage: "eye.slash")
                            .font(.caption).foregroundStyle(Color(.secondaryLabel))
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if saving == title.id { ProgressView() } else {
                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(saving != nil)
    }

    /// Two movies called Godzilla get their years.
    private func name(_ item: PlexItem) -> String {
        guard let year = item.year, titles.count(where: { $0.item.familyTitle == item.familyTitle }) > 1 else { return item.familyTitle }
        return "\(item.familyTitle) (\(String(year)))"
    }

    private func reload() async {
        api = await model.ownerServerAPI()
        do {
            titles = try await model.exceptions()
            loaded = true
            failed = false
        } catch { failed = true }
    }

    private func change(_ item: PlexItem, to audience: KidExceptionTitle.Audience?, had labels: Set<String>) {
        saving = item.ratingKey
        Task {
            do {
                try await model.setException(item, for: audience, had: labels)
            } catch PlexError.badStatus(let code) where code == 401 || code == 403 {
                problem = "This phone is signed in with a Plex account that can't change the family's library. Sign in to Miru with the family's main Plex account."
            } catch {
                problem = error.localizedDescription
            }
            // Whatever happened, show what Plex really has now.
            await reload()
            await model.session?.refreshLabels(every: 0)
            saving = nil
        }
    }
}

/// "Both kids", then each kid.
private struct AudienceButtons: View {
    let kids: [PlexHomeUser]
    let pick: (KidExceptionTitle.Audience) -> Void

    var body: some View {
        Button(KidExceptionTitle.name(for: kids, of: kids), systemImage: "person.2") { pick(.everyone) }
        if kids.count > 1 {
            ForEach(kids) { kid in Button("Only \(kid.title)", systemImage: "person") { pick(.only(kid)) } }
        }
    }
}

/// The whole cover, never cropped.
private struct ExceptionCover: View {
    let item: PlexItem
    let api: PlexServerAPI?

    var body: some View {
        WebPicture(url: api?.imageURL(item.posterPath, width: 240, height: 360))
            .frame(width: 60, height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Finds a movie or show, then asks who it's for.
private struct ExceptionPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let already: Set<String>
    let add: (PlexItem, KidExceptionTitle.Audience) -> Void

    @State private var query = ""
    @State private var results: [PlexItem] = []
    @State private var api: PlexServerAPI?
    @State private var searching = false
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            List(results) { item in
                Menu {
                    Section("Who can see it?") {
                        AudienceButtons(kids: model.kids) { audience in
                            add(item, audience)
                            dismiss()
                        }
                    }
                } label: {
                    HStack(spacing: 14) {
                        ExceptionCover(item: item, api: api)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.familyTitle).font(.headline).foregroundStyle(Color.primary)
                            Text([item.isShow ? "Show" : "Movie", item.year.map(String.init), item.contentRating].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(Color(.secondaryLabel))
                            if already.contains(item.ratingKey) { Text("Already on the list").font(.caption).foregroundStyle(Color(.secondaryLabel)) }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "plus.circle")
                    }
                    .contentShape(Rectangle())
                }
                .disabled(already.contains(item.ratingKey))
            }
            .overlay {
                if results.isEmpty {
                    if searching { ProgressView() } else if query.count >= 2 { ContentUnavailableView.search(text: query) } else {
                        ContentUnavailableView("Search for a movie or show", systemImage: "magnifyingglass")
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies and shows")
            .searchFocused($typing)
            .onAppear { typing = true }
            .navigationTitle("Add a title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task(id: query) {
                let text = query.trimmingCharacters(in: .whitespaces)
                guard text.count >= 2 else { results = []; return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                searching = true
                if api == nil { api = await model.ownerServerAPI() }
                let youtube = Set(((try? await api?.sections()) ?? []).filter(Session.isYouTube).map(\.key))
                let found = (try? await api?.search(text, limit: 40)) ?? []
                guard !Task.isCancelled else { return }
                results = found.filter { item in
                    (item.isMovie || item.isShow) && !(item.librarySectionID.map { youtube.contains(String($0)) } ?? false)
                }
                searching = false
            }
        }
    }
}
