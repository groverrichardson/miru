import SwiftUI

/// One page for everything a family puts in themselves: what it's for, whether it's on, and what works without it.
struct OwnSetupView: View {
    @Environment(AppModel.self) private var model
    @State private var address = OwnSetup.typedAddress
    @State private var servers: [PlexServerFinder.Found] = []
    @State private var looking = true
    @State private var badAddress = false
    @State private var hasLiveTV: Bool?
    @State private var plexPass: Bool?

    var body: some View {
        List {
            Section {
                if looking {
                    HStack { ProgressView(); Text("Looking…").foregroundStyle(.secondary) }
                } else if servers.isEmpty {
                    state("No server answers", "exclamationmark.triangle.fill", .orange)
                } else {
                    ForEach(servers, id: \.id) { server in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name)
                                Text(server.baseURL.host() ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        .accessibilityElement(children: .combine)
                    }
                }
                TextField("Address, only if it isn't found", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                    .onSubmit(useAddress)
                if address != OwnSetup.typedAddress { Button("Use this address", action: useAddress) }
            } header: { Text("Your Plex server") } footer: {
                Text("**What it's for:** all your movies and shows. Miru finds the server through your Plex account. If it can't, type the address, like nas:32400.\n**Without it:** only the made-up family under Look around first.")
            }

            PodcastKeySection()

            Section {
                switch hasLiveTV {
                case nil: HStack { ProgressView(); Text("Looking…").foregroundStyle(.secondary) }
                case true?: state("Found a guide", "checkmark.circle.fill", .green)
                case false?: state("No guide on your servers", "minus.circle", .secondary)
                }
            } header: { Text("Live TV") } footer: {
                Text("**What it's for:** the Live TV tab. It needs Live TV set up on one of your Plex servers, with channels made from titles in your own library. Miru finds it by itself.\n**Without it:** the tab stays empty. Everything else works.")
            }

            Section {
                switch plexPass {
                case nil: HStack { ProgressView(); Text("Asking Plex…").foregroundStyle(.secondary) }
                case true?: state("On this account", "checkmark.circle.fill", .green)
                case false?: state("Not on this account", "minus.circle", .secondary)
                }
            } header: { Text("Plex Pass") } footer: {
                Text("**What it's for:** downloads. Plex keeps them for Plex Pass. Watching away from home can need a paid Plex plan too.\n**Without it:** everything plays from the server at home.")
            }

            Section {
                Edition.hasICloud ? state("Built in", "checkmark.circle.fill", .green) : state("Not built in", "minus.circle", .secondary)
            } header: { Text("iCloud") } footer: {
                Text("**What it's for:** the same settings on every device, and the Kids' Hub away from home. It's switched on in Local.xcconfig before the app is built, and needs a paid Apple developer account.\n**Without it:** settings stay on each device, and the Kids' Hub works between devices on the home Wi-Fi.")
            }

            Section {} header: { Text("Nothing to put in") } footer: {
                Text("**Apple Music** uses the subscription on this device.\n**Google speakers** are found on the Wi-Fi.\n**Spoken lines** use this device's own voice. To record your own with ElevenLabs, see tools/make_voice_lines.py in the code.\n**Voice search and captions** work on the device.")
            }
        }
        .navigationTitle("Your server and keys")
        .navigationBarTitleDisplayMode(.inline)
        .task { await look() }
        .alert("That isn't an address", isPresented: $badAddress) { Button("OK") {} } message: { Text("It looks like nas:32400, or http://nas.local:32400.") }
    }

    private func state(_ words: String, _ symbol: String, _ color: Color) -> some View {
        Label { Text(words) } icon: { Image(systemName: symbol).foregroundStyle(color) }
    }

    private func useAddress() {
        guard OwnSetup.setServerAddress(address) else { return badAddress = true }
        address = OwnSetup.typedAddress
        Task { await look() }
    }

    private func look() async {
        looking = true
        servers = await model.ownerServers()
        looking = false
        plexPass = await PlexPass.isActive()
        var found = false
        for server in servers where await LiveTVAPI(baseURL: server.baseURL, token: server.token).guideID() != nil { found = true }
        hasLiveTV = found
    }
}

private struct PodcastKeySection: View {
    @State private var key = ""
    @State private var secret = ""
    @State private var isSet = PodcastKeys.areSet
    @State private var checking = false
    @State private var problem: String?
    @FocusState private var typing: Bool

    var body: some View {
        Section {
            if isSet {
                Label { Text("Your key is in") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                Button("Take the key out", role: .destructive) { PodcastKeys.save(nil); isSet = PodcastKeys.areSet }
            } else {
                TextField("Key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled().focused($typing)
                // Called a one-time code so iOS doesn't offer to save it as a password. It goes in the app's own keychain.
                SecureField("Secret", text: $secret).textContentType(.oneTimeCode).focused($typing)
                Button { save() } label: { HStack { Text("Check and save"); if checking { Spacer(); ProgressView() } } }
                    .disabled(key.isEmpty || secret.isEmpty || checking)
                if let problem { Text(problem).foregroundStyle(.orange) }
                Link("Get a free key at podcastindex.org", destination: URL(string: "https://api.podcastindex.org/signup")!)
            }
        } header: { Text("Podcast search") } footer: {
            Text("**What it's for:** searching for podcasts, and new kids' shows on the Listen tab. Podcast Index is an open directory, and the key is free. It stays in this device's keychain, and goes to your other devices locked with your family code.\n**Without it:** add a podcast by its address, under Podcasts.")
        }
    }

    private func save() {
        let keys = PodcastKeys(key: key.trimmingCharacters(in: .whitespacesAndNewlines), secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
        (checking, problem, typing) = (true, nil, false)
        Task {
            do {
                try await PodcastDirectory.check(keys)
                PodcastKeys.save(keys)
                (key, secret, isSet) = ("", "", true)
            } catch { problem = error.localizedDescription }
            checking = false
        }
    }
}

/// Under Podcasts: any show by the address of its feed.
struct AddByAddressSection: View {
    @Environment(AppModel.self) private var model
    @State private var typed = ""
    @State private var working = false
    @State private var note: String?

    var body: some View {
        Section {
            TextField("Address of the podcast's feed", text: $typed)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(add)
            Button { add() } label: { HStack { Text("Add"); if working { Spacer(); ProgressView() } } }.disabled(typed.isEmpty || working)
            if let note { Text(note).foregroundStyle(.secondary) }
        } header: { Text("Add by address") } footer: {
            Text("Every podcast has a feed address, often called RSS, on its own website.")
        }
    }

    private func add() {
        guard !typed.isEmpty, !working else { return }
        (working, note) = (true, nil)
        Task {
            if let show = await PodcastAddress.show(at: typed) {
                model.rules.addPodcast(show)
                (typed, note) = ("", "Added \(show.title).")
            } else { note = "There's no podcast at that address, or it's marked explicit." }
            working = false
        }
    }
}
