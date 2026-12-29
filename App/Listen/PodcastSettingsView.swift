import SwiftUI

/// Grown-ups add any podcast here (not only kids' shows) and take shows away.
struct PodcastSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var found: [PodcastShow] = []
    @State private var searching = false

    var body: some View {
        List {
            Section {
                ForEach(model.rules.podcasts) { show in
                    row(show, detail: show.addedBy.map { "Added by \($0)" })
                }
                .onDelete { offsets in
                    for index in offsets { model.rules.removePodcast(id: model.rules.podcasts[index].id) }
                }
            } header: {
                Text("On the Listen tab")
            } footer: {
                if model.rules.podcasts.isEmpty { Text("None yet. Add one below.") }
            }

            if canSearch {
            Section("Add a podcast") {
                TextField("Search podcasts", text: $query)
                    .submitLabel(.search)
                    .onSubmit { Task { await search() } }
                if searching { ProgressView() }
                ForEach(found) { show in
                    let have = model.rules.podcasts.contains { $0.id == show.id }
                    Button {
                        if !have { model.rules.addPodcast(show) }
                    } label: {
                        HStack {
                            row(show, detail: show.author)
                            Spacer()
                            Image(systemName: have ? "checkmark.circle.fill" : "plus.circle")
                                .foregroundStyle(have ? .green : .accentColor)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            }
        }
        .navigationTitle("Podcasts")
    }

    /// The public code searches with a key of the family's own.
    private var canSearch: Bool {
        true
    }

    private func row(_ show: PodcastShow, detail: String?) -> some View {
        HStack(spacing: 12) {
            CoverArt(url: show.artwork, size: 44, corner: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(show.title).lineLimit(1)
                if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        searching = true
        found = await PodcastDirectory.search(term, kidsOnly: false)
        searching = false
    }
}
