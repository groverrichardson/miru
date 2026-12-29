import SwiftUI

/// Things the family doesn't have yet. Kids click one to ask for it.
struct TVWishesView: View {
    @Environment(Session.self) private var session
    @Environment(FeedStore.self) private var feeds
    private var model: WishModel { feeds.wishes }
    @State private var selected: WishItem?

    private var myWishes: [WishRequest] {
        session.rules.document.requests
            .filter { $0.profileUUID == session.user.uuid && $0.status == .asked }
            .sorted { $0.askedAt > $1.askedAt }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if !myWishes.isEmpty {
                    TVRow {
                        TVRowHeader(symbol: "star.fill", title: "My Wishes", color: .sunshine)
                    } content: {
                        ForEach(myWishes) { wish in
                            // Focusable so the row can be scrolled, but there is nothing more to do with one.
                            Button {} label: { TVWishPoster(thumb: wish.thumb, title: wish.title, asked: true) }
                                .buttonStyle(TVFocusStyle())
                        }
                    }
                }
                ForEach(model.rows) { row in
                    TVRow {
                        TVRowHeader(symbol: row.symbol, title: row.title, color: row.color)
                    } content: {
                        ForEach(row.items) { item in
                            Button { selected = item } label: {
                                TVWishPoster(
                                    thumb: item.thumb,
                                    title: item.title,
                                    asked: session.rules.hasAsked(item.guid, profileUUID: session.user.uuid)
                                )
                            }
                            .buttonStyle(TVFocusStyle())
                        }
                    }
                }
                if model.loaded && model.rows.isEmpty && myWishes.isEmpty {
                    Text("Nothing new to wish for right now.")
                        .font(.kid(40, .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 120)
                }
            }
            .padding(.vertical, 30)
        }
        .tvShowsWhenReady(model.loaded)
        // A new store means learning time just started or ended, so this page loads again.
        .task(id: ObjectIdentifier(feeds)) { if !model.loaded { await model.load(session) } }
        .fullScreenCover(item: $selected) { item in
            TVWishDetail(item: item).environment(session)
        }
    }
}

/// Poster for something not at home yet. A star marks it as "you can ask" or "you asked".
struct TVWishPoster: View {
    let thumb: String?
    let title: String
    let asked: Bool
    var width: CGFloat = TV.poster

    var body: some View {
        PlexPicture(path: thumb, width: width, height: width * 1.5)
            .overlay(alignment: .topTrailing) {
                Image(systemName: asked ? "star.fill" : "star")
                    .font(.system(size: width * 0.15, weight: .heavy))
                    .foregroundStyle(asked ? Color.ink : .white)
                    .frame(width: width * 0.28, height: width * 0.28)
                    .background(Circle().fill(asked ? Color.sunshine : Color.black.opacity(0.55)))
                    .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .accessibilityLabel(asked ? "\(title), asked for" : title)
    }
}

/// One big star button: "Ask for it!"
struct TVWishDetail: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let item: WishItem
    @State private var score: CommonSense?

    private var asked: Bool { session.rules.hasAsked(item.guid, profileUUID: session.user.uuid) }

    var body: some View {
        ZStack {
            SkyBackground()
            HStack(spacing: 90) {
                TVWishPoster(thumb: item.thumb, title: item.title, asked: asked, width: 400)
                VStack(alignment: .leading, spacing: 34) {
                    Text(item.title)
                        .font(.kid(64))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                    if let score { KidCommonSense(score: score, size: 32) }
                    Text(asked ? "You asked for this one!" : "We don't have this one yet.")
                        .font(.kid(36, .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    TVPill(symbol: asked ? "checkmark" : "star.fill", label: asked ? "Asked!" : "Ask for it!",
                           color: asked ? .mint : .sunshine, action: ask)
                    if let summary = item.summary, !summary.isEmpty {
                        TVPill(symbol: "speaker.wave.2.fill", label: "Read it to me", color: .skyBlue) {
                            Speaker.shared.say("\(item.title). \(summary)")
                        }
                    }
                }
                .frame(maxWidth: 900, alignment: .leading)
            }
            .padding(TV.side)
        }
        .onExitCommand { dismiss() }
        .task { score = await PlexDiscoverAPI(userToken: session.userToken).commonSense(ratingKey: item.ratingKey) }
        .onDisappear { Speaker.shared.stop() }
    }

    private func ask() {
        guard !asked else { return }
        session.askForIt(item)
        Speaker.shared.say(.asked)
    }
}
