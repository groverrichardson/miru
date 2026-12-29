import Observation
import SwiftUI

/// Things the family doesn't have yet. Kids tap the star to ask for one.
struct WishView: View {
    @Environment(Session.self) private var session
    @Environment(\.kidMetrics) private var metrics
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
            LazyVStack(alignment: .leading, spacing: metrics.roomy ? 34 : 26) {
                if !myWishes.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        RowHeader(symbol: "star.fill", title: "My Wishes", color: .sunshine)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: metrics.rowSpacing) {
                                ForEach(myWishes) { wish in
                                    WishPoster(thumb: wish.thumb, title: wish.title, asked: true)
                                }
                            }
                            .padding(.horizontal, metrics.sidePadding)
                            .padding(.bottom, 12)
                        }
                    }
                }
                ForEach(model.rows) { row in
                    VStack(alignment: .leading, spacing: 14) {
                        RowHeader(symbol: row.symbol, title: row.title, color: row.color)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: metrics.rowSpacing) {
                                ForEach(row.items) { item in
                                    Button { selected = item } label: {
                                        WishPoster(
                                            thumb: item.thumb,
                                            title: item.title,
                                            asked: session.rules.hasAsked(item.guid, profileUUID: session.user.uuid)
                                        )
                                    }
                                    .buttonStyle(BouncyButtonStyle())
                                }
                            }
                            .padding(.horizontal, metrics.sidePadding)
                            .padding(.bottom, 12)
                        }
                    }
                }
                if !model.loaded {
                    MiruLoading().frame(height: 1)
                } else if model.rows.isEmpty && myWishes.isEmpty {
                    Text("Nothing new to wish for right now.")
                        .font(.kid(22, .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 130)
        }
        .showsWhenReady(model.loaded, kid: true)
        // A new store means learning time just started or ended, so this page loads again.
        .task(id: ObjectIdentifier(feeds)) { if !model.loaded { await model.load(session) } }
        .refreshable { await model.load(session) }
        .sheet(item: $selected) { item in
            WishDetailView(item: item).environment(session)
        }
    }
}

/// Poster for something not at home yet. A star marks it as "you can ask" or "you asked".
struct WishPoster: View {
    @Environment(\.kidMetrics) private var metrics
    let thumb: String?
    let title: String
    let asked: Bool
    var width: CGFloat?

    var body: some View {
        let w = width ?? metrics.posterWidth
        PlexPicture(path: thumb, width: w, height: w * 1.5)
            .overlay(alignment: .topTrailing) {
                Image(systemName: asked ? "star.fill" : "star")
                    .font(.system(size: w * 0.15, weight: .heavy))
                    .foregroundStyle(asked ? Color.ink : .white)
                    .frame(width: w * 0.28, height: w * 0.28)
                    .background(Circle().fill(asked ? Color.sunshine : Color.black.opacity(0.55)))
                    .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: w * 0.13, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
            .accessibilityLabel(asked ? "\(title), asked for" : title)
    }
}

/// One big star button: "Ask for it!"
struct WishDetailView: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let item: WishItem
    @State private var score: CommonSense?

    private var asked: Bool { session.rules.hasAsked(item.guid, profileUUID: session.user.uuid) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            SkyBackground()
            ScrollView {
                VStack(spacing: 22) {
                    WishPoster(thumb: item.thumb, title: item.title, asked: asked, width: 220)
                        .padding(.top, 70)
                    Text(item.title)
                        .font(.kid(30))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    if let score { KidCommonSense(score: score, size: 18) }
                    Text(asked ? "You asked for this one!" : "We don't have this one yet.")
                        .font(.kid(19, .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    HStack(spacing: 16) {
                        Button(action: ask) {
                            PictureLabel(symbol: asked ? "checkmark" : "star.fill", color: asked ? .mint : .sunshine, size: 76, wide: true)
                        }
                        .buttonStyle(BouncyButtonStyle())
                        .accessibilityLabel(asked ? "Asked!" : "Ask for it!")
                        .disabled(asked)
                        if let summary = item.summary, !summary.isEmpty {
                            Button { Speaker.shared.say("\(item.title). \(summary)") } label: {
                                IconBubble(symbol: "speaker.wave.2.fill", color: .skyBlue, size: 76)
                            }
                            .buttonStyle(BouncyButtonStyle())
                            .accessibilityLabel("Read it to me")
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 24, weight: .heavy))
                    .foregroundStyle(Color.ink)
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(.white))
            }
            .buttonStyle(BouncyButtonStyle())
            .padding(18)
            .accessibilityLabel("Close")
        }
        .task { score = await PlexDiscoverAPI(userToken: session.userToken).commonSense(ratingKey: item.ratingKey) }
        .onDisappear { Speaker.shared.stop() }
    }

    private func ask() {
        session.askForIt(item)
        Speaker.shared.say(.asked)
    }
}
