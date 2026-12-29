import SafariServices
import SwiftUI

/// The first start, for a family nobody here knows: what this is, the sign-in, a passcode, the library, and who the
/// kids are. Once per device. Everything in it can be changed later in Parent Settings.
enum FirstStart {
    static let key = "setup.done"
    static var isDone: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

// MARK: - Before the sign-in

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.lookAround) private var lookAround
    @State private var page: Page?
    @State private var working = false
    @State private var waiting: Task<Void, Never>?

    private enum Page: Identifiable {
        case plex(URL), help, privacy
        var id: String { switch self { case .plex: "plex"; case .help: "help"; case .privacy: "privacy" } }
    }

    var body: some View {
        ZStack {
            Marquee.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 28) {
                    MiruTraceLoader(size: 88).padding(.top, 48).accessibilityHidden(true)
                    VStack(spacing: 10) {
                        Text("Welcome to \(Edition.name)").font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                        Text("Your family's own movies and shows, with a side for the kids and a side for you.")
                            .font(.system(size: 18)).foregroundStyle(Marquee.dim)
                    }
                    .multilineTextAlignment(.center)
                    VStack(alignment: .leading, spacing: 20) {
                        line("externaldrive.connected.to.line.below", "Works with your Plex server", "It plays what's already on it. Nothing comes with the app.")
                        line("person.2.fill", "Everybody gets their own side", "Big pictures for the kids. The whole library for you.")
                        line("lock.fill", "You decide what they see", "By age, by title and by time of day.")
                    }
                    .padding(22)
                    .background(RoundedRectangle(cornerRadius: 22).fill(Marquee.surface))
                    VStack(spacing: 16) {
                        SetupButton(title: working ? "Waiting for Plex…" : "Connect Plex", busy: working, action: signIn)
                        if working {
                            Button("Stop waiting", action: stop).foregroundStyle(Marquee.dim).frame(minHeight: 44)
                        } else {
                            Button(action: lookAround.start) {
                                Text("Look around first").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 54)
                                    .background(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.35), lineWidth: 1.5))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(QuietPressStyle())
                            .accessibilityHint("Opens a made-up family with made-up movies. No Plex needed.")
                        }
                        Text("You sign in on Plex's own page. \(Edition.name) never sees your password.")
                            .font(.footnote).foregroundStyle(Marquee.faint).multilineTextAlignment(.center)
                        HStack(spacing: 28) {
                            Button("I don't have Plex yet") { page = .help }
                            Button("Privacy") { page = .privacy }
                        }
                        .font(.subheadline.weight(.semibold)).tint(Marquee.gold).frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 32)
                .frame(maxWidth: 540).frame(maxWidth: .infinity)
            }
            // On an iPad there's room left over, so the page sits in the middle.
            .defaultScrollAnchor(.center, for: .alignment)
        }
        .sheet(item: $page) { page in
            switch page {
            case .plex(let url): SafariPage(url: url).ignoresSafeArea()
            case .help: ReadingPage(title: "What you need", text: Self.needs)
            case .privacy: ReadingPage(title: "Privacy", text: AboutTexts.privacy)
            }
        }
    }

    private static let needs = """
    \(Edition.name) is a player. It shows the movies and shows that are on your own Plex server, so it needs one to work.

    **What Plex is**
    Plex is a separate program that runs on a computer or a network drive at home. It keeps your movies and shows in order. It isn't made by us, and it has its own account and its own terms.

    **To get started**
    1. Install Plex Media Server on a computer that stays on.
    2. Add your movies and shows to it.
    3. In Plex, under Plex Home, add a profile for each kid.
    4. Come back here and connect.

    Some Plex features, like watching away from home, can need a paid Plex plan.
    """

    private func line(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Marquee.gold).frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(.white)
                Text(detail).font(.subheadline).foregroundStyle(Marquee.dim)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func signIn() {
        working = true
        waiting = Task {
            do {
                let (pin, url) = try await model.beginSignIn()
                page = .plex(url)
                try await model.finishSignIn(pin: pin)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { model.errorMessage = error.localizedDescription }
            }
            page = nil
            working = false
        }
    }

    private func stop() { waiting?.cancel() }
}

private struct SafariPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

// MARK: - After the sign-in

struct FirstStartView: View {
    @Environment(AppModel.self) private var model
    let onDone: () -> Void
    @State private var step = Step.passcode
    @State private var firstTry: String?

    private enum Step: Int, CaseIterable { case passcode, library, kids, extras }

    var body: some View {
        ZStack {
            Marquee.background.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ForEach(Step.allCases, id: \.self) { one in
                        Capsule().fill(one.rawValue <= step.rawValue ? Marquee.gold : Marquee.raised).frame(height: 5)
                    }
                }
                .frame(maxWidth: 420).padding(.horizontal, 24).padding(.top, 14)
                .accessibilityElement().accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")
                switch step {
                case .passcode: passcode
                case .library: LibraryStep { go(.kids) }
                case .kids: KidsStep { go(.extras) }
                case .extras: ExtrasStep(onDone: finish)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            // Somebody already chose a passcode on another device with the same Apple Account.
            if let owner, model.rules.rules(for: owner.uuid).lock != nil, step == .passcode { step = .library }
        }
    }

    private var owner: PlexHomeUser? { model.users.first(where: \.admin) }

    private var passcode: some View {
        PasscodeView(
            title: firstTry == nil ? "Pick a passcode for grown-ups" : "Type it once more",
            subtitle: firstTry == nil ? "It keeps the kids out of your side and out of the settings." : "So we know it's right",
            check: { firstTry == nil || $0 == firstTry },
            onPass: { code in
                guard firstTry != nil else { return firstTry = code }
                save(code)
                go(.library)
            },
            alternative: firstTry == nil ? nil : ("Start over", { firstTry = nil }),
            closesOnPass: false, countsGuesses: false, canClose: false
        )
        .id(firstTry ?? "first")
    }

    private func save(_ code: String) {
        guard let owner else { return }
        model.rules.update(owner.uuid) {
            $0.lock = .passcode
            $0.passcodeHash = GrownUpCheck.hash(code, profile: owner.uuid)
        }
        // The same four digits open the Kids' Hub, so there's only one to remember.
        HubStore.shared.updateSettings { $0.passcodeHash = HubFamily.passcodeHash(code) }
    }

    private func go(_ next: Step) { withAnimation(.easeInOut(duration: 0.25)) { step = next } }

    private func finish() {
        HubStore.shared.setKids(from: model)
        FirstStart.isDone = true
        onDone()
    }
}

/// Finds the server and says what's on it, or what to do when it can't.
private struct LibraryStep: View {
    @Environment(AppModel.self) private var model
    let onNext: () -> Void
    @State private var servers: [PlexServerFinder.Found] = []
    @State private var chosen: String?
    @State private var sections: [PlexSection] = []
    @State private var looking = true

    var body: some View {
        StepPage(title: looking ? "Looking for your library…" : (servers.isEmpty ? "No library found" : "Here's your library"),
                 detail: looking ? nil : (servers.isEmpty ? "Plex didn't name a server that answers right now." : "These are the movies and shows your family can pick from.")) {
            if looking {
                MiruTraceLoader(size: 60).padding(.vertical, 40)
            } else if servers.isEmpty {
                Card {
                    tip("Is the computer with Plex on it switched on?")
                    tip("Is this device on the same Wi-Fi?")
                    tip("If iOS asked about your local network, did you allow it? You can check in Settings, Privacy & Security, Local Network.")
                }
            } else {
                if servers.count > 1 {
                    Card {
                        ForEach(servers, id: \.id) { server in
                            Button { pick(server) } label: {
                                HStack {
                                    Text(server.name).foregroundStyle(.white)
                                    Spacer()
                                    Image(systemName: chosen == server.id ? "checkmark.circle.fill" : "circle").foregroundStyle(chosen == server.id ? Marquee.gold : Marquee.faint)
                                }
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(chosen == server.id ? .isSelected : [])
                        }
                    }
                }
                Card {
                    ForEach(sections) { section in
                        HStack(spacing: 14) {
                            Image(systemName: section.type == "movie" ? "film" : "tv").foregroundStyle(Marquee.gold).frame(width: 28)
                            Text(section.title).foregroundStyle(.white)
                            Spacer()
                            Text(section.type == "movie" ? "Movies" : "Shows").foregroundStyle(Marquee.faint)
                        }
                        .frame(minHeight: 36)
                        .accessibilityElement(children: .combine)
                    }
                    if sections.isEmpty { Text("There are no movie or show libraries on this server yet. Add one in Plex, then look again.").foregroundStyle(Marquee.dim) }
                }
            }
        } buttons: {
            if !looking {
                if servers.isEmpty || sections.isEmpty {
                    SetupButton(title: "Look again") { Task { await look() } }
                    Button("Go on without it", action: onNext).foregroundStyle(Marquee.dim).frame(minHeight: 44)
                } else {
                    SetupButton(title: "Next", action: onNext)
                }
            }
        }
        .task { await look() }
    }

    private func tip(_ text: String) -> some View {
        Label { Text(text).foregroundStyle(.white) } icon: { Image(systemName: "questionmark.circle").foregroundStyle(Marquee.gold) }
    }

    private func look() async {
        looking = true
        servers = await model.ownerServers()
        chosen = PlexServerFinder.chosenServerID
        if servers.count == 1 { chosen = servers[0].id }
        // With several, the one with the most to watch is the likely one.
        var best: (id: String, sections: [PlexSection])?
        for server in servers {
            let found = await libraries(server)
            if server.id == chosen { best = (server.id, found); break }
            if best == nil || found.count > best!.sections.count { best = (server.id, found) }
        }
        (chosen, sections) = (best?.id, best?.sections ?? [])
        if servers.count > 1, let chosen { await model.chooseServer(id: chosen) }
        looking = false
    }

    private func pick(_ server: PlexServerFinder.Found) {
        chosen = server.id
        Task {
            await model.chooseServer(id: server.id)
            sections = await libraries(server)
        }
    }

    private func libraries(_ server: PlexServerFinder.Found) async -> [PlexSection] {
        ((try? await PlexServerAPI(baseURL: server.baseURL, token: server.token).sections()) ?? []).filter { $0.type == "movie" || $0.type == "show" }
    }
}

/// Who's a kid, and how old. Without a birthday nobody can tell what fits, so each kid needs one.
private struct KidsStep: View {
    @Environment(AppModel.self) private var model
    let onNext: () -> Void
    @State private var checking = false

    private var others: [PlexHomeUser] { model.users.filter { !$0.admin && !$0.guest } }
    private var missing: [PlexHomeUser] { others.filter { model.mode(for: $0) == .kid && model.rules.rules(for: $0.uuid).birthday == nil } }

    var body: some View {
        StepPage(title: others.isEmpty ? "Add your kids in Plex" : "Who are the kids?",
                 detail: others.isEmpty
                    ? "\(Edition.name) uses the profiles from your Plex Home, and so far there's only yours."
                    : "Kids get the big pictures, and only what fits their age. Birthdays stay on your devices and in your own iCloud.") {
            if others.isEmpty {
                Card {
                    Text("On plex.tv, open **Account Settings**, then **Plex Home**, and add a managed user for each kid. Then come back and tap Check again.")
                        .foregroundStyle(.white)
                }
            }
            ForEach(others) { user in
                Card { person(user) }
            }
        } buttons: {
            if others.isEmpty {
                SetupButton(title: checking ? "Checking…" : "Check again", busy: checking) {
                    checking = true
                    Task { await model.reloadProfiles(); checking = false }
                }
                Button("Do this later", action: onNext).foregroundStyle(Marquee.dim).frame(minHeight: 44)
            } else {
                SetupButton(title: missing.isEmpty ? "Next" : "Add \(missing[0].title)'s birthday", isOn: missing.isEmpty) {
                    // Whoever wasn't touched keeps what Plex said, written down so it can't change by itself.
                    for user in others { let mode = model.mode(for: user); model.rules.update(user.uuid) { $0.mode = mode } }
                    onNext()
                }
            }
        }
    }

    @ViewBuilder private func person(_ user: PlexHomeUser) -> some View {
        let isKid = model.mode(for: user) == .kid
        HStack(spacing: 14) {
            AsyncImage(url: user.thumb.flatMap(URL.init)) { $0.resizable().scaledToFill() } placeholder: {
                ZStack { Marquee.raised; Text(String(user.title.prefix(1))).font(.title2.weight(.semibold)).foregroundStyle(.white) }
            }
            .frame(width: 52, height: 52).clipShape(Circle()).accessibilityHidden(true)
            Text(user.title).font(.title3.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 8)
            Picker("\(user.title) is a", selection: Binding(get: { isKid }, set: { kid in model.rules.update(user.uuid) { $0.mode = kid ? .kid : .grownUp } })) {
                Text("Kid").tag(true)
                Text("Grown-up").tag(false)
            }
            .pickerStyle(.segmented).frame(width: 172).labelsHidden()
        }
        if isKid {
            if let birthday = model.rules.rules(for: user.uuid).birthday {
                let age = Calendar.current.dateComponents([.year], from: birthday, to: Date()).year ?? 0
                DatePicker(selection: Binding(get: { birthday }, set: { date in model.rules.update(user.uuid) { $0.birthday = date } }),
                           in: Self.dates, displayedComponents: .date) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Birthday")
                        // Said out loud, so a date nobody changed doesn't slip through.
                        Text(age == 1 ? "1 year old" : "\(age) years old").font(.subheadline.weight(.semibold)).foregroundStyle(Marquee.gold)
                    }
                }
                    .foregroundStyle(.white)
            } else {
                Button { model.rules.update(user.uuid) { $0.birthday = Self.start } } label: {
                    Label("Add birthday", systemImage: "birthday.cake").font(.headline).foregroundStyle(Marquee.gold).frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 12).stroke(Marquee.gold.opacity(0.6)))
                }
                .buttonStyle(QuietPressStyle())
            }
        }
    }

    private static let start = Calendar.current.date(byAdding: .year, value: -6, to: Calendar.current.startOfDay(for: Date()))!
    static let dates = Calendar.current.date(byAdding: .year, value: -18, to: Date())!...Date()
}

/// The two things families ask for first. Both are off until somebody wants them.
private struct ExtrasStep: View {
    @Environment(AppModel.self) private var model
    let onDone: () -> Void
    @State private var breaks = false
    @State private var limit = false

    var body: some View {
        StepPage(title: "Two things you may want", detail: "Both are off for now. You can change these and much more under Parents.") {
            Card {
                Toggle(isOn: $breaks) { words("Screen breaks", "Every 20 minutes the kids get something fun to do away from the screen.") }
            }
            Card {
                Toggle(isOn: $limit) { words("A daily limit", "One hour on weekdays and two on weekends, on the kids' iPads and phones. Listening doesn't count.") }
            }
            Card {
                words("Chores and bedtime", "Lists with pictures, timers and a surprise animal at the end. Open the Kids' Hub to set them up.")
            }
        } buttons: {
            SetupButton(title: "Start watching") {
                for kid in model.kids { model.rules.update(kid.uuid) { $0.breaks = breaks } }
                HubStore.shared.updateSettings { $0.clockOn = limit }
                onDone()
            }
        }
        .tint(Marquee.gold)
    }

    private func words(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).foregroundStyle(.white)
            Text(detail).font(.subheadline).foregroundStyle(Marquee.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - A kid nobody gave a birthday

/// Instead of the kid's side, for a profile that's new since the first start, or was just made a kid's. Nothing
/// shows until a grown-up says how old they are.
struct AgeFirstView: View {
    @Environment(AppModel.self) private var model
    let user: PlexHomeUser
    @State private var asking = false
    @State private var picking = false
    @State private var birthday = Calendar.current.date(byAdding: .year, value: -6, to: Calendar.current.startOfDay(for: Date()))!
    private var age: Int { Calendar.current.dateComponents([.year], from: birthday, to: Date()).year ?? 0 }

    var body: some View {
        ZStack {
            Marquee.background.ignoresSafeArea()
            StepPage(title: picking ? "When is \(user.title)'s birthday?" : "Almost ready, \(user.title)!",
                     detail: picking ? "It decides which movies and shows fit. You can change it later." : "A grown-up has to add your birthday first. Then your shows are here.") {
                if picking {
                    Card {
                        DatePicker("Birthday", selection: $birthday, in: KidsStep.dates, displayedComponents: .date)
                            .datePickerStyle(.wheel).labelsHidden().frame(maxWidth: .infinity)
                        Text(age == 1 ? "1 year old" : "\(age) years old").font(.headline).foregroundStyle(Marquee.gold).frame(maxWidth: .infinity)
                    }
                }
            } buttons: {
                if picking {
                    SetupButton(title: "Save") {
                        model.rules.update(user.uuid) { $0.birthday = birthday }
                        model.refreshCurrentSession()
                    }
                } else {
                    SetupButton(title: "I'm a grown-up") { asking = true }
                    Button("Somebody else is watching") { model.leaveProfile() }.foregroundStyle(Marquee.dim).frame(minHeight: 44)
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $asking) { ParentGateView { picking = true } }
    }
}

// MARK: - Pieces

private struct StepPage<Content: View, Buttons: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    Text(title).font(.system(size: 30, weight: .bold)).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
                    if let detail { Text(detail).font(.system(size: 17)).foregroundStyle(Marquee.dim) }
                }
                .multilineTextAlignment(.center).padding(.top, 36).padding(.bottom, 12)
                content
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) { buttons }
                .padding(.horizontal, 24).padding(.vertical, 12)
                .frame(maxWidth: 560).frame(maxWidth: .infinity)
                .background(Marquee.background.opacity(0.94).ignoresSafeArea(edges: .bottom))
        }
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 18).fill(Marquee.surface))
    }
}

struct SetupButton: View {
    let title: String
    var busy = false
    var isOn = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if busy { ProgressView().tint(.black) }
                Text(title).font(.system(size: 19, weight: .semibold))
            }
            .foregroundStyle(isOn ? .black : .white.opacity(0.7))
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(RoundedRectangle(cornerRadius: 16).fill(isOn ? Marquee.gold : Marquee.raised))
        }
        .buttonStyle(QuietPressStyle())
        .disabled(busy || !isOn)
    }
}
