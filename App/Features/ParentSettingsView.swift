import SwiftUI

/// The grown-up side: who gets the kid look, and which titles are hidden from whom.
/// Always reached through the math lock.
struct ParentSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var exceptionCount: Int?

    var body: some View {
        NavigationStack {
            List {
                RequestsSection()
                Section {
                    NavigationLink { ExceptionsView() } label: {
                        LabeledContent {
                            if let exceptionCount { Text("\(exceptionCount)") }
                        } label: {
                            Label("Exceptions", systemImage: "checkmark.seal")
                        }
                    }
                } footer: {
                    Text("Movies and shows the kids can see even though they're past the age rule.")
                }
                .task { exceptionCount = (try? await model.exceptions())?.count ?? exceptionCount }
                Section("Profiles") {
                    ForEach(model.users) { user in
                        NavigationLink {
                            ProfileRulesView(user: user)
                        } label: {
                            HStack {
                                Text(user.title)
                                Spacer()
                                Text(model.mode(for: user) == .kid ? "Kid" : "Grown-up")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    NavigationLink {
                        PodcastSettingsView()
                    } label: {
                        LabeledContent("Podcasts", value: "\(model.rules.podcasts.count)")
                    }
                } footer: {
                    Text("Shows on the kids' Listen tab. Kids can also add clean kids' shows they find.")
                }
                ServerSection()
                VoiceSection()
                Section {
                    LabeledContent("Smart voice search", value: VoiceSearch.smartModelAvailable ? "On" : "Not on this device")
                } footer: {
                    Text("Voice search always works by title. On devices with Apple Intelligence it also understands descriptions like “the one with the blue dog”. Nothing your kids say leaves the device.")
                }
                Section {
                    NavigationLink { OwnSetupView() } label: { Label("Your server and keys", systemImage: "key.horizontal") }
                } footer: {
                    Text("What Miru is connected to, what each thing is for, and what works without it.")
                }
                AboutSection()
                Section {
                    Button("Sign out of Plex", role: .destructive) {
                        dismiss()
                        model.signOut()
                    }
                }
            }
            .navigationTitle("Parent Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .arrivalNote()
    }
}

private struct ProfileRulesView: View {
    @Environment(AppModel.self) private var model
    let user: PlexHomeUser
    @State private var picker: TitlePicker.Purpose?
    @State private var allowed: [PlexItem] = []
    @State private var blocked: [(item: PlexItem, label: String)] = []
    @State private var saving = false

    private static let movieLadder = ["G", "PG", "PG-13", "R"]
    private static let showLadder = ["TV-Y", "TV-Y7", "TV-G", "TV-PG", "TV-14", "TV-MA"]

    private var rules: ProfileRules { model.rules.rules(for: user.uuid) }
    private var filters: PlexUserFilters { model.plexFilters[user.id] ?? PlexUserFilters(movies: "", television: "") }
    private var movieRatings: [String] { PlexUserFilters.ratings(in: filters.movies) }
    private var showRatings: [String] { PlexUserFilters.ratings(in: filters.television) }

    var body: some View {
        List {
            Section {
                Picker("Look", selection: Binding(
                    get: { model.mode(for: user) },
                    set: { newMode in
                        model.rules.update(user.uuid) { $0.mode = newMode }
                        model.refreshCurrentSession()
                    }
                )) {
                    Text("Kid").tag(ProfileMode.kid)
                    Text("Grown-up").tag(ProfileMode.grownUp)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Kid profiles get the big-button look and need \(Edition.isPublic ? "a grown-up" : "the math question") to leave.")
            }

            if model.mode(for: user) == .kid {
                Section {
                    if Edition.isPublic, rules.birthday == nil {
                        // A made-up date here would look like a real one.
                        Button("Add a birthday", systemImage: "birthday.cake") {
                            model.rules.update(user.uuid) { $0.birthday = Calendar.current.date(byAdding: .year, value: -6, to: Calendar.current.startOfDay(for: Date())) }
                            model.refreshCurrentSession()
                        }
                    } else {
                    DatePicker("Birthday", selection: Binding(
                        get: { rules.birthday(forProfileNamed: user.title) ?? Calendar.current.date(byAdding: .year, value: -6, to: Date())! },
                        set: { date in
                            model.rules.update(user.uuid) { $0.birthday = date }
                            model.refreshCurrentSession()
                        }
                    ), in: ...Date(), displayedComponents: .date)
                    }
                    NavigationLink {
                        AudienceReviewView(user: user)
                    } label: {
                        LabeledContent("Not made for kids", value: "Ages " + AgeBand.of(birthday: rules.birthday(forProfileNamed: user.title)).label)
                    }
                    if let limit = TitleAge.limit(forKidAged: rules.birthday(forProfileNamed: user.title).flatMap { Calendar.current.dateComponents([.year], from: $0, to: Date()).year }) {
                        LabeledContent("Common Sense age", value: "Up to \(limit)")
                    }
                } header: {
                    Text("Made for kids")
                } footer: {
                    Text("\(user.title) sees movies and shows up to a year above their age, going by Common Sense Media. The Wish List follows the same limit. Titles with no score go by their regular rating. To show one anyway, add it to Exceptions, on the first page.\(Edition.isPublic ? "" : " YouTube isn't checked.")\n\nSome titles fit \(user.title)'s ratings but are made for grown-ups, like \(Edition.isPublic ? "a courtroom drama" : "a legal drama") or a home-renovation show. Those are held back by genre, and the check loosens as \(user.title) gets older. \(AudienceChecker.available ? "On this device Apple's built-in AI double-checks each title." : "On devices with Apple Intelligence, the built-in AI also double-checks each title.")")
                }
            }

            if !Edition.isPublic {
            Section {
                Toggle("Play the next video", isOn: Binding(
                    get: { rules.playsNextVideo },
                    set: { on in
                        model.rules.update(user.uuid) { $0.autoplayVideos = on }
                        model.refreshCurrentSession()
                    }
                ))
            } header: {
                Text("YouTube videos")
            } footer: {
                Text("On: when a video ends, the next one from the same channel starts. Off: it stops after one video.")
            }
            }

            Section {
                let isKid = model.mode(for: user) == .kid, hub = HubStore.shared
                let status = LearningStatus(name: user.title, own: rules.learningOn(isKid: isKid), settings: isKid ? hub.plan.settings : HubSettings(), ends: rules.learningEnds)
                Toggle(isOn: Binding(
                    get: { status.on },
                    set: { on in
                        model.rules.update(user.uuid) { $0.learningTime = on }
                        // It needs the family's switch too, or nothing would happen.
                        if on, isKid, !hub.learningAllowed { hub.updateSettings { $0.setLearning(true, today: HubDay.key(Date())) } }
                        model.refreshCurrentSession()
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Learning time")
                        Text(status.words).font(.caption).foregroundStyle(status.on ? Color.green : Marquee.dim)
                    }
                }
                if status.on {
                    DatePicker("Until", selection: Binding(
                        get: {
                            Calendar.current.date(bySettingHour: rules.learningEnds / 60, minute: rules.learningEnds % 60, second: 0, of: Date()) ?? Date()
                        },
                        set: { date in
                            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                            model.rules.update(user.uuid) { $0.learningUntilMinutes = (parts.hour ?? 10) * 60 + (parts.minute ?? 0) }
                            model.refreshCurrentSession()
                        }
                    ), displayedComponents: .hourAndMinute)
                }
            } footer: {
                Text("When on, \(user.title) only sees educational titles until this time on weekdays. Saturdays and Sundays are free. Turning it on here also turns it on in the Kids' Hub, where one switch covers the whole family. Educational means anything in a Plex collection with Educational in its name\(Edition.isPublic ? "" : ", plus the YouTube channels marked educational").")
            }

            Section {
                let isKid = model.mode(for: user) == .kid
                Toggle("Screen breaks", isOn: Binding(
                    get: { rules.breaksOn(isKid: isKid) },
                    set: { on in model.rules.update(user.uuid) { $0.breaks = on } }
                ))
                if rules.breaksOn(isKid: isKid) {
                    Picker("Break every", selection: Binding(
                        get: { rules.breakEvery },
                        set: { minutes in model.rules.update(user.uuid) { $0.breakEveryMinutes = minutes } }
                    )) {
                        ForEach([10, 15, 20, 30, 45, 60], id: \.self) { Text("\($0) minutes").tag($0) }
                    }
                    Picker("Break length", selection: Binding(
                        get: { rules.breakLength },
                        set: { seconds in model.rules.update(user.uuid) { $0.breakSeconds = seconds } }
                    )) {
                        ForEach([60, 120, 180, 300], id: \.self) { Text($0 == 60 ? "1 minute" : "\($0 / 60) minutes").tag($0) }
                    }
                }
            } header: {
                Text("Breaks")
            } footer: {
                Text("Watching and browsing both count. A timer shows in the corner for the last five minutes, and a show with under five minutes left gets to finish first. The break covers the screen with something to do away from it. Being away from the app for a minute starts the count over. Grown-ups can end a break early.")
            }

            if user.admin {
                Section("Ratings") { Text("The account owner can watch everything.") }
            } else {
                ratingSection("Movie ratings", ladder: Self.movieLadder, chosen: movieRatings, isMovies: true)
                ratingSection("TV ratings", ladder: Self.showLadder, chosen: showRatings, isMovies: false)

                // A kid's allowed titles live on the one Exceptions page.
                if model.mode(for: user) != .kid {
                Section {
                    ForEach(allowed) { item in
                        LabeledContent(item.title, value: item.contentRating ?? "")
                            .swipeActions {
                                Button("Remove", role: .destructive) { change { try await model.removeAllowance(item, for: user) } }
                            }
                    }
                    Button { picker = .allow } label: { Label("Allow a title", systemImage: "checkmark.circle") }
                        .disabled(movieRatings.isEmpty && showRatings.isEmpty)
                } header: {
                    Text("Always allowed for \(user.title)")
                } footer: {
                    Text("For a title above \(user.title)'s ratings. It gets the label \(AppModel.allowLabel(for: user)) in Plex, so every Plex app allows it too.")
                }
                }
            }

            Section {
                ForEach(blocked, id: \.item.ratingKey) { entry in
                    LabeledContent(entry.item.title, value: entry.label == Session.blockEveryoneLabel ? "All kids" : "")
                        .swipeActions {
                            Button("Show again", role: .destructive) {
                                change { try await model.unblock(entry.item, label: entry.label) }
                            }
                        }
                }
                // Titles hidden before blocking moved to Plex tags. They only apply on this device.
                ForEach(rules.hidden.sorted { $0.value < $1.value }, id: \.key) { key, title in
                    LabeledContent(title, value: "This device")
                        .swipeActions {
                            Button("Show again", role: .destructive) {
                                model.rules.unhide(key: key, from: user.uuid)
                                model.refreshCurrentSession()
                            }
                        }
                }
                Button { picker = .hide } label: { Label("Block a title", systemImage: "eye.slash") }
            } header: {
                Text("Blocked for \(user.title)")
            } footer: {
                Text("Blocked titles disappear from \(user.title)'s rows, search, voice and suggestions in this app on every device. They are tagged in Plex, but the official Plex app does not hide them.")
            }
        }
        .navigationTitle(user.title)
        .disabled(saving)
        .overlay { if saving { ProgressView().controlSize(.large) } }
        .task { await reload() }
        .sheet(item: $picker, onDismiss: { Task { await reload(); model.refreshCurrentSession() } }) { purpose in
            TitlePicker(user: user, purpose: purpose)
        }
    }

    private func ratingSection(_ title: String, ladder: [String], chosen: [String], isMovies: Bool) -> some View {
        // Show the usual ratings plus any unusual ones already set in Plex.
        let options = ladder + chosen.filter { !ladder.contains($0) }
        return Section {
            ForEach(options, id: \.self) { rating in
                Toggle(rating, isOn: Binding(
                    get: { chosen.contains(rating) },
                    set: { on in
                        var next = chosen.filter { $0 != rating }
                        if on { next.append(rating) }
                        change {
                            try await model.setRatings(
                                movies: isMovies ? next : movieRatings,
                                television: isMovies ? showRatings : next,
                                for: user
                            )
                        }
                    }
                ))
                // Switching the last one off would remove the limit completely, so it stays on.
                .disabled(chosen == [rating])
            }
        } header: {
            Text(title)
        } footer: {
            Text(chosen.isEmpty
                ? "No limit is set in Plex, so \(user.title) can watch every rating. Switch one on to start limiting."
                : "Saved to your Plex account, so it holds in every Plex app. One rating always stays on.")
        }
    }

    private func reload() async {
        allowed = await model.allowedTitles(for: user)
        blocked = await model.blockedTitles(for: user)
    }

    private func change(_ work: @escaping () async throws -> Void) {
        saving = true
        Task {
            do { try await work() } catch { model.errorMessage = error.localizedDescription }
            await reload()
            model.refreshCurrentSession()
            saving = false
        }
    }
}

/// Search the whole library and tap a title to hide it from, or allow it for, one profile.
private struct TitlePicker: View {
    enum Purpose: String, Identifiable {
        case hide, allow
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let user: PlexHomeUser
    let purpose: Purpose

    @State private var query = ""
    @State private var results: [PlexItem] = []
    @State private var done: Set<String> = []
    @State private var api: PlexServerAPI?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List(results.filter { !model.rules.rules(for: user.uuid).hides($0) || purpose == .allow }) { item in
                Button { pick(item) } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.title)
                            Text([item.isShow ? "Show" : "Movie", item.year.map(String.init), item.contentRating].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: done.contains(item.ratingKey) ? "checkmark.circle.fill" : (purpose == .hide ? "eye.slash" : "plus.circle"))
                    }
                }
                .tint(.primary)
                .disabled(done.contains(item.ratingKey))
            }
            .overlay {
                if failed {
                    ContentUnavailableView("Can't reach the server", systemImage: "wifi.slash")
                } else if results.isEmpty {
                    ContentUnavailableView("Search for a movie or show", systemImage: "magnifyingglass")
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle(purpose == .hide ? "Block for \(user.title)" : "Allow for \(user.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: query) {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await search()
            }
        }
    }

    private func pick(_ item: PlexItem) {
        switch purpose {
        case .hide:
            done.insert(item.ratingKey)
            Task {
                do {
                    try await model.block(item, for: user)
                } catch {
                    done.remove(item.ratingKey)
                    model.errorMessage = error.localizedDescription
                }
            }
        case .allow:
            done.insert(item.ratingKey)
            Task {
                do {
                    try await model.allow(item, for: user)
                } catch {
                    done.remove(item.ratingKey)
                    model.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else {
            results = []
            return
        }
        if api == nil {
            api = await model.ownerServerAPI()
            failed = api == nil
        }
        guard let api else { return }
        let found = (try? await api.search(text, limit: 20)) ?? []
        results = found.filter { $0.isMovie || $0.isShow }
    }
}

/// What the kids have asked for. Newest first.
private struct RequestsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let pending = model.rules.pendingRequests
        Section {
            if pending.isEmpty {
                Text("No requests right now.").foregroundStyle(.secondary)
            }
            ForEach(pending) { request in
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.title).font(.headline)
                    Text(details(request)).font(.caption).foregroundStyle(.secondary)
                }
                .swipeActions(edge: .trailing) {
                    Button("No thanks", role: .destructive) { model.rules.setStatus(.declined, for: request.id) }
                }
                .swipeActions(edge: .leading) {
                    Button("Got it") { model.rules.setStatus(.arrived, for: request.id) }.tint(.green)
                }
            }
        } header: {
            Text("Requests")
        } footer: {
            Text("Swipe right when you've added it, left to say no. A request also clears itself once the title shows up on your server.")
        }
    }

    private func details(_ request: WishRequest) -> String {
        let kind = request.isShow ? "Show" : "Movie"
        let parts = [kind, request.year.map(String.init), request.contentRating].compactMap { $0 }
        let when = request.askedAt.formatted(.relative(presentation: .named))
        return "\(parts.joined(separator: " · ")) · \(request.profileName) asked \(when)"
    }
}

/// Only shown when the account has more than one Plex server.
private struct ServerSection: View {
    @Environment(AppModel.self) private var model
    @State private var servers: [PlexServerFinder.Found] = []
    @State private var chosen = PlexServerFinder.chosenServerID ?? ""

    var body: some View {
        Group {
            if servers.count > 1 {
                Section {
                    Picker("Server", selection: $chosen) {
                        Text("Automatic").tag("")
                        ForEach(servers, id: \.id) { server in Text(server.name).tag(server.id) }
                    }
                } footer: {
                    Text("Automatic picks the server with the most movie and show libraries.")
                }
            }
        }
        .task { servers = await model.ownerServers() }
        .onChange(of: chosen) { _, id in
            Task {
                if id.isEmpty {
                    PlexServerFinder.chosenServerID = nil
                } else {
                    await model.chooseServer(id: id)
                }
            }
        }
    }
}

/// Picks the read-aloud voice for this device.
private struct VoiceSection: View {
    @State private var voices: [VoiceOption] = []
    @State private var chosen = ""

    var body: some View {
        Section {
            Picker("Voice", selection: $chosen) {
                Text("Best available").tag("")
                ForEach(voices) { voice in Text(voice.label).tag(voice.id) }
            }
            Button("Play a sample") {
                // Reads a description-style sentence, since that is what this voice is used for.
                Speaker.shared.say("Once upon a time, three friends set off on a big adventure.")
            }
        } header: {
            Text("Voice for reading descriptions")
        } footer: {
            Text(footer)
        }
        .task {
            voices = Speaker.shared.installedVoices()
            chosen = Speaker.shared.chosenVoiceID ?? ""
        }
        .onChange(of: chosen) { _, id in
            Speaker.shared.chosenVoiceID = id.isEmpty ? nil : id
        }
    }

    private var footer: String {
        let best = voices.first?.tier ?? 1
        let using = Speaker.shared.currentVoice?.label ?? "the basic voice"
        if best >= 2 {
            return "Using \(using). This is set per device."
        }
        return "This device only has basic voices, which sound robotic. For a much better one, free: open Settings, Accessibility, Read & Speak, Voices, English, then download a voice marked Premium or Enhanced (Ava and Zoe are good). The app picks it up by itself."
    }
}

/// Every title the "made for kids" check holds back from one kid, with a switch to let any of them through.
private struct AudienceReviewView: View {
    @Environment(AppModel.self) private var model
    let user: PlexHomeUser
    @State private var entries: [(item: PlexItem, kept: Bool, judgedBy: String)] = []
    @State private var loading = true

    var body: some View {
        List {
            if loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if entries.isEmpty {
                Text("Nothing is held back for \(user.title).").foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(entries, id: \.item.ratingKey) { entry in
                        Toggle(isOn: Binding(
                            get: { entry.kept },
                            set: { on in setKept(entry.item, on) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.item.title)
                                Text(detail(entry)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("\(entries.filter { !$0.kept }.count) held back")
                } footer: {
                    Text("Switch a title on to show it to \(user.title) anyway.")
                }
            }
        }
        .navigationTitle("Not Made for Kids")
        .task { await load() }
    }

    private func detail(_ entry: (item: PlexItem, kept: Bool, judgedBy: String)) -> String {
        let parts: [String?] = [entry.item.year.map(String.init), entry.item.contentRating, entry.item.genres.prefix(3).joined(separator: ", "), "by " + entry.judgedBy]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func load() async {
        loading = true
        if let session = await model.reviewSession(for: user) {
            entries = await session.audienceReview()
        }
        loading = false
    }

    private func setKept(_ item: PlexItem, _ on: Bool) {
        let key = item.guid ?? item.ratingKey
        model.rules.update(user.uuid) { rules in
            var list = rules.showAnyway ?? [:]
            if on { list[key] = item.title } else { list[key] = nil }
            rules.showAnyway = list
        }
        if let index = entries.firstIndex(where: { $0.item.ratingKey == item.ratingKey }) {
            entries[index].kept = on
        }
        model.refreshCurrentSession()
    }
}
