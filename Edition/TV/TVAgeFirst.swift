import SwiftUI

/// Instead of the kid's side, for a kid without a birthday. Nothing shows until a grown-up says how old they are.
/// A TV remote is no fun for picking dates, so it asks for the age. The exact birthday can be set on a phone.
struct TVAgeFirstView: View {
    @Environment(AppModel.self) private var model
    let user: PlexHomeUser
    @State private var asking = false
    @State private var picking = false

    var body: some View {
        ZStack {
            TVGBackground()
            VStack(spacing: 44) {
                Text(picking ? "How old is \(user.title)?" : "Almost ready, \(user.title)!")
                    .font(.system(size: 60, weight: .semibold)).foregroundStyle(.white)
                Text(picking ? "It decides which movies and shows fit. You can set the exact birthday on an iPhone or iPad."
                     : "A grown-up has to add your age first. Then your shows are here.")
                    .font(.system(size: 32)).foregroundStyle(Marquee.dim).multilineTextAlignment(.center)
                if picking {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(170), spacing: 26), count: 6), spacing: 26) {
                        ForEach(1...17, id: \.self) { age in
                            Button { save(age) } label: { Text("\(age)").font(.system(size: 44, weight: .semibold)).frame(width: 170, height: 110) }
                                .buttonStyle(TVGTile())
                                .accessibilityLabel(age == 1 ? "1 year old" : "\(age) years old")
                        }
                    }
                    .focusSection()
                } else {
                    HStack(spacing: 40) {
                        Button { asking = true } label: { Label("I'm a grown-up", systemImage: "lock.fill").padding(.horizontal, 36).padding(.vertical, 22) }
                        Button { model.leaveProfile() } label: { Label("Somebody else is watching", systemImage: "person.2.fill").padding(.horizontal, 36).padding(.vertical, 22) }
                    }
                    .font(.headline).buttonStyle(TVGTile(corner: 40))
                }
            }
            .padding(TV.side)
        }
        .fullScreenCover(isPresented: $asking) { TVParentGate { picking = true } }
        .onExitCommand { if picking { picking = false } else { model.leaveProfile() } }
    }

    private func save(_ age: Int) {
        model.rules.update(user.uuid) { $0.birthday = Calendar.current.date(byAdding: .year, value: -age, to: Calendar.current.startOfDay(for: Date())) }
        model.refreshCurrentSession()
    }
}
