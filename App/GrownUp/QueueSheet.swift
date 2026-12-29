import SwiftUI

/// The drawer over the grown-up player: what's playing, what's next and more like it.
/// Tap anything in Up Next to jump to it. Drag to reorder, swipe to remove.
struct QueueSheet: View {
    let nowPlaying: PlexItem?
    @Binding var upNext: [PlexItem]
    let suggestions: [PlexItem]
    let onJump: (PlexItem) -> Void
    let onPlayNow: (PlexItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editMode = EditMode.inactive

    var body: some View {
        NavigationStack {
            List {
                if let nowPlaying {
                    Section("Now Playing") {
                        QueueRow(item: nowPlaying, playing: true)
                    }
                }
                Section {
                    if upNext.isEmpty {
                        Text("Nothing's lined up. Add something from below.")
                            .font(.subheadline)
                            .foregroundStyle(Marquee.dim)
                    }
                    ForEach(upNext) { item in
                        Button { onJump(item) } label: { QueueRow(item: item) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Play Now", systemImage: "play.fill") { onJump(item) }
                                Button("Move to Top", systemImage: "arrow.up.to.line") { upNext.playNext(item) }
                                Button("Remove", systemImage: "minus.circle", role: .destructive) {
                                    upNext.removeAll { $0.ratingKey == item.ratingKey }
                                }
                            }
                    }
                    .onMove { upNext.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { upNext.remove(atOffsets: $0) }
                } header: {
                    HStack {
                        Text(upNext.count > 1 ? "Up Next · \(upNext.count)" : "Up Next")
                        Spacer()
                        if upNext.count > 1 {
                            Button("Shuffle", systemImage: "shuffle") { upNext.shuffle() }
                                .labelStyle(.iconOnly)
                                .accessibilityLabel("Shuffle what's next")
                            Button("Clear") { upNext.removeAll() }
                                .padding(.leading, 12)
                        }
                    }
                }
                let more = suggestions.filter { item in !upNext.contains { $0.ratingKey == item.ratingKey } }
                if !more.isEmpty {
                    Section("More Like This") {
                        ForEach(more) { item in
                            HStack {
                                Button { onPlayNow(item) } label: { QueueRow(item: item) }
                                    .buttonStyle(.plain)
                                Menu {
                                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { upNext.playNext(item) }
                                    Button("Add to Queue", systemImage: "text.append") { upNext.addToQueue(item) }
                                    Button("Play Now", systemImage: "play.fill") { onPlayNow(item) }
                                } label: {
                                    Image(systemName: "plus.circle").font(.title3).foregroundStyle(Marquee.gold)
                                        .frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Add \(item.familyTitle) to the queue")
                            }
                        }
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .scrollContentBackground(.hidden)
            .navigationTitle("Up Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if upNext.count > 1 {
                        Button(editMode.isEditing ? "Done Editing" : "Edit") {
                            withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// One title in the queue: picture, name and episode.
struct QueueRow: View {
    let item: PlexItem
    var playing = false

    var body: some View {
        HStack(spacing: 12) {
            PlexPicture(path: item.isEpisode ? (item.thumb ?? item.widePath) : (item.widePath ?? item.posterPath), width: 96, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    if playing {
                        Image(systemName: "waveform").font(.headline).foregroundStyle(Marquee.gold)
                            .padding(6).background(Circle().fill(.black.opacity(0.6)))
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.familyTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(Marquee.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var detail: String {
        if item.isEpisode {
            return "S\(item.parentIndex ?? 0) E\(item.index ?? 0) · \(item.title)"
        }
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        if let minutes = item.duration.map({ $0 / 60000 }), minutes > 0 { parts.append("\(minutes) min") }
        return parts.joined(separator: " · ")
    }
}
