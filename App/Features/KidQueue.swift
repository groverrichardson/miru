import SwiftUI

/// Slides up over the video. "Up next" is the line of things waiting to play: tap one to
/// jump to it, hold one down to move it up or take it out. "More to watch" is other things of
/// the same kind, which can be watched now or added to the line.
struct KidQueueTray: View {
    @Environment(\.kidMetrics) private var metrics
    @Binding var upNext: [PlexItem]
    let suggestions: [PlexItem]
    let onJump: (PlexItem) -> Void
    let onPick: (PlexItem) -> Void
    let onEdit: () -> Void
    let onClose: () -> Void

    private enum Part { case upNext, more }
    @State private var part: Part?

    private var showing: Part {
        if let part, part == .upNext ? !upNext.isEmpty : !more.isEmpty { return part }
        return upNext.isEmpty ? .more : .upNext
    }

    private var more: [PlexItem] {
        suggestions.filter { item in !upNext.contains { $0.ratingKey == item.ratingKey } }
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 12) {
                // Side by side when there's room; on a narrow phone the buttons drop to a second line.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        partButtons
                        Spacer(minLength: 8)
                        actionButtons
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) { partButtons }
                        HStack(spacing: 10) {
                            Spacer()
                            actionButtons
                        }
                    }
                }
                .padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        if showing == .upNext {
                            ForEach(Array(upNext.enumerated()), id: \.element.ratingKey) { index, item in
                                Button { onJump(item) } label: {
                                    WideCard(item: item, isVideo: item.isMovie)
                                        .overlay(alignment: .topLeading) { numberBadge(index + 1) }
                                }
                                .buttonStyle(BouncyButtonStyle())
                                .contextMenu {
                                    Button("Watch now", systemImage: "play.fill") { onJump(item) }
                                    if index > 0 {
                                        Button("Watch next", systemImage: "arrow.up.to.line") {
                                            withAnimation { upNext.playNext(item) }
                                        }
                                    }
                                    Button("Take out", systemImage: "minus.circle", role: .destructive) {
                                        withAnimation { upNext.removeAll { $0.ratingKey == item.ratingKey } }
                                    }
                                }
                            }
                        } else {
                            ForEach(more) { item in
                                Button { onPick(item) } label: {
                                    WideCard(item: item, isVideo: item.isMovie)
                                }
                                .buttonStyle(BouncyButtonStyle())
                                .contextMenu {
                                    Button("Watch now", systemImage: "play.fill") { onPick(item) }
                                    Button("Watch next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                                        withAnimation { upNext.playNext(item) }
                                    }
                                    Button("Add to Up next", systemImage: "text.append") {
                                        withAnimation { upNext.addToQueue(item) }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                // Without a set height the row stretches to fill the screen and the tray ends up at the top.
                .frame(height: metrics.wideWidth * 9 / 16 + 66)
            }
            .padding(.top, 14)
            .padding(.bottom, 18)
            .background(
                LinearGradient(colors: [.black.opacity(0.0), .black.opacity(0.85), .black.opacity(0.95)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )
        }
    }

    @ViewBuilder
    private var partButtons: some View {
        if !upNext.isEmpty {
            partButton("Up next", symbol: "list.bullet", count: upNext.count, part: .upNext)
        }
        if !more.isEmpty {
            partButton("More to watch", symbol: "square.grid.2x2.fill", count: nil, part: .more)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if showing == .upNext && upNext.count > 1 {
            roundButton("shuffle", label: "Mix up what's next") {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { upNext.shuffle() }
            }
            roundButton("arrow.up.arrow.down", label: "Change the order", action: onEdit)
        }
        roundButton("chevron.down", label: "Close", action: onClose)
    }

    private func partButton(_ title: String, symbol: String, count: Int?, part target: Part) -> some View {
        let selected = showing == target
        return Button {
            withAnimation(.easeOut(duration: 0.2)) { part = target }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                if let count { Text("\(count)").monospacedDigit().opacity(0.75) }
            }
            .font(.kid(20))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(selected ? Color.ink : .white)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Capsule().fill(selected ? AnyShapeStyle(Color.sunshine) : AnyShapeStyle(.white.opacity(0.22))))
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(Circle().fill(.white.opacity(0.22)))
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(label)
    }

    private func numberBadge(_ number: Int) -> some View {
        Text("\(number)")
            .font(.kid(18))
            .monospacedDigit()
            .foregroundStyle(Color.ink)
            .frame(minWidth: 34, minHeight: 34)
            .padding(.horizontal, 4)
            .background(Capsule().fill(Color.sunshine))
            .padding(10)
    }
}

/// Drag the handles to change the order of what's next, or tap the red circle to take one out.
struct KidQueueEditor: View {
    @Binding var upNext: [PlexItem]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(upNext.enumerated()), id: \.element.ratingKey) { index, item in
                    HStack(spacing: 12) {
                        Text("\(index + 1)").font(.kid(18)).monospacedDigit().frame(minWidth: 28)
                        PlexPicture(path: item.isEpisode ? (item.thumb ?? item.widePath) : (item.widePath ?? item.posterPath), width: 112, height: 63)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.familyTitle).font(.kid(18)).lineLimit(1)
                            if item.isEpisode {
                                Text(item.title).font(.kid(15, .semibold)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                .onMove { upNext.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { upNext.remove(atOffsets: $0) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Up next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Mix up", systemImage: "shuffle") { withAnimation { upNext.shuffle() } }
                        .disabled(upNext.count < 2)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.font(.kid(18))
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
