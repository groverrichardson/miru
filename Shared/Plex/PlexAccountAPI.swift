import Foundation

/// Talks to plex.tv: sign-in, the Plex Home profiles, and finding the server.
enum PlexAccountAPI {
    private static let base = URL(string: "https://plex.tv")!

    private static func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return parts.url!
    }

    // MARK: Sign-in with a link code (no password ever touches this app)

    /// `strong` makes a long code for a web page link. Without it Plex gives the short
    /// four-character code a person types at plex.tv/link, which is what a TV shows.
    static func createPin(strong: Bool = true) async throws -> PlexPin {
        let request = PlexHTTP.request(url("api/v2/pins", strong ? ["strong": "true"] : [:]), method: "POST", token: nil)
        return try await PlexHTTP.json(PlexPin.self, for: request)
    }

    static func checkPin(id: Int) async throws -> PlexPin {
        try await PlexHTTP.json(PlexPin.self, for: PlexHTTP.request(url("api/v2/pins/\(id)"), token: nil))
    }

    /// Where a short code is typed in. Shown on the TV as words and as a QR picture.
    static let linkPage = URL(string: "https://plex.tv/link")!

    /// The Plex page where the owner approves this device.
    static func authURL(for pin: PlexPin) -> URL {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MIRU_DEV_PLEX"] != nil { return PlexHTTP.standIn(URL(string: "https://plex.tv/allow")!) }
        #endif
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        let fragment = [
            "clientID=\(enc(PlexClientInfo.clientIdentifier))",
            "code=\(enc(pin.code))",
            "context%5Bdevice%5D%5Bproduct%5D=\(enc(PlexClientInfo.product))",
        ].joined(separator: "&")
        return URL(string: "https://app.plex.tv/auth#?\(fragment)")!
    }

    // MARK: Plex Home

    static func homeUsers(token: String) async throws -> [PlexHomeUser] {
        let request = PlexHTTP.request(url("api/v2/home/users"), token: token)
        return try await PlexHTTP.json(PlexHomeUsers.self, for: request).users
    }

    /// Switches to a Home profile and returns that profile's own token.
    static func switchUser(uuid: String, pin: String?, token: String) async throws -> String {
        var query: [String: String] = [:]
        if let pin, !pin.isEmpty { query["pin"] = pin }
        let request = PlexHTTP.request(url("api/v2/home/users/\(uuid)/switch", query), method: "POST", token: token)
        do {
            return try await PlexHTTP.json(PlexSwitchedUser.self, for: request).authToken
        } catch PlexError.badStatus(let code) where code == 401 || code == 403 {
            throw PlexError.wrongPin
        }
    }

    static func resources(token: String) async throws -> [PlexResource] {
        let request = PlexHTTP.request(
            url("api/v2/resources", ["includeHttps": "1", "includeRelay": "1"]),
            token: token
        )
        return try await PlexHTTP.json([PlexResource].self, for: request)
    }

    /// Saves a profile's rating and label limits to the Plex account. Owner only.
    /// Both strings are always sent so one can't be dropped by accident.
    static func updateFilters(userID: Int, filters: PlexUserFilters, ownerToken: String) async throws {
        var request = PlexHTTP.request(
            url("api/friends/\(userID)", ["filterMovies": filters.movies, "filterTelevision": filters.television]),
            method: "PUT",
            token: ownerToken
        )
        request.setValue("application/xml", forHTTPHeaderField: "Accept")
        try await PlexHTTP.data(for: request)
    }

    /// The rating and label limits already set in Plex for each profile, keyed by user id.
    /// Only the account owner can read these.
    static func userFilters(ownerToken: String) async throws -> [Int: PlexUserFilters] {
        var request = PlexHTTP.request(url("api/users"), token: ownerToken)
        request.setValue("application/xml", forHTTPHeaderField: "Accept")
        let data = try await PlexHTTP.data(for: request)
        let delegate = UserFilterParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.filters
    }
}

private final class UserFilterParser: NSObject, XMLParserDelegate {
    var filters: [Int: PlexUserFilters] = [:]

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes: [String: String]
    ) {
        guard elementName == "User", let id = attributes["id"].flatMap(Int.init) else { return }
        filters[id] = PlexUserFilters(
            movies: attributes["filterMovies"] ?? "",
            television: attributes["filterTelevision"] ?? ""
        )
    }
}

/// Finds the family's server and the first address it answers on, preferring the home network.
enum PlexServerFinder {
    struct Found {
        let id: String
        let name: String
        let baseURL: URL
        let token: String
        /// On the home network, not over the internet.
        var isHome = false
    }

    private static let chosenKey = "plex.homeServerID"

    /// The server a parent picked in settings, if any.
    static var chosenServerID: String? {
        get { UserDefaults.standard.string(forKey: chosenKey) }
        set { UserDefaults.standard.set(newValue, forKey: chosenKey) }
    }

    /// Every server this profile can reach right now.
    static func reachable(userToken: String) async throws -> [Found] {
        if Sample.isOn { return [Sample.found(userToken)] }
        return try await lookUp(userToken: userToken).found
    }

    /// `all` is false when one of the servers didn't answer.
    private static func lookUp(userToken: String) async throws -> (found: [Found], all: Bool) {
        let servers = try await PlexAccountAPI.resources(token: userToken)
            .filter { $0.provides.contains("server") && $0.accessToken != nil }
        let answered = await withTaskGroup(of: (Int, Found)?.self) { group in
            for (position, server) in servers.enumerated() {
                group.addTask {
                    guard let token = server.accessToken else { return nil }
                    // An address typed in the settings goes first, when it really is this server.
                    if let own = OwnSetup.serverAddress {
                        let typed = Found(id: server.clientIdentifier, name: server.name, baseURL: own, token: token, isHome: true)
                        if await stillAnswers(typed, within: 4) { return (position, typed) }
                    }
                    let ordered = server.connections.sorted { rank($0) < rank($1) }
                    guard let url = await firstReachable(ordered, token: token) else { return nil }
                    let isHome = ordered.contains { $0.local && !$0.relay && $0.uri == url.absoluteString }
                    return (position, Found(id: server.clientIdentifier, name: server.name, baseURL: url, token: token, isHome: isHome))
                }
            }
            var found: [(Int, Found)] = []
            for await result in group { if let result { found.append(result) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return (answered, answered.count == servers.count)
    }

    /// An account can own more than one server (a Live TV box next to the main library).
    /// Uses the parent's pick when there is one, otherwise the server with the most movie and show libraries.
    /// Goes straight to the home address that worked last time. The full lookup runs beside it: it takes over when that
    /// address is gone, and otherwise keeps what's remembered fresh for the next opening.
    static func find(userToken: String, preferredID: String? = chosenServerID) async throws -> Found {
        if Sample.isOn { return Sample.found(userToken) }
        let round = LastHomeServer.round
        let full = Task {
            let (server, sure) = try await choose(userToken: userToken, preferredID: preferredID)
            LastHomeServer.learn(server, sure: sure, userToken: userToken, pick: preferredID, round: round)
            return server
        }
        if let last = LastHomeServer.last(userToken: userToken, pick: preferredID), await stillAnswers(last) { return last }
        return try await full.value
    }

    /// Asks with the token, so an address that now belongs to something else or a sign-in that has ended doesn't count.
    /// One second is what the full lookup gives the home address too, so being away from home costs nothing extra.
    private static func stillAnswers(_ server: Found, within seconds: TimeInterval = 1) async -> Bool {
        struct Answer: Decodable {
            let MediaContainer: Container
            struct Container: Decodable { let machineIdentifier: String? }
        }
        var request = PlexHTTP.request(server.baseURL.appendingPathComponent("/"), token: server.token, timeout: seconds)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return (try? await PlexHTTP.json(Answer.self, for: request))?.MediaContainer.machineIdentifier == server.id
    }

    /// `sure` is false when the pick could be another one once every server answers.
    private static func choose(userToken: String, preferredID: String?) async throws -> (server: Found, sure: Bool) {
        let (servers, all) = try await lookUp(userToken: userToken)
        if let preferredID, let match = servers.first(where: { $0.id == preferredID }) { return (match, true) }
        // A picked server that's off for now is still the pick.
        let sure = all && preferredID == nil
        if servers.count <= 1 {
            guard let only = servers.first else { throw PlexError.noServer }
            return (only, sure)
        }
        var best: (server: Found, libraries: Int)?
        for server in servers {
            let sections = (try? await PlexServerAPI(baseURL: server.baseURL, token: server.token).sections()) ?? []
            let count = sections.filter { $0.type == "movie" || $0.type == "show" }.count
            if best == nil || count > best!.libraries { best = (server, count) }
        }
        guard let best else { throw PlexError.noServer }
        return (best.server, sure)
    }

    private static func rank(_ connection: PlexConnection) -> Int {
        if connection.relay { return 2 }
        return connection.local ? 0 : 1
    }

    private static func firstReachable(_ connections: [PlexConnection], token: String) async -> URL? {
        await withTaskGroup(of: (Int, URL)?.self) { group in
            for (position, connection) in connections.enumerated() {
                guard let url = URL(string: connection.uri) else { continue }
                group.addTask {
                    let request = PlexHTTP.request(url.appendingPathComponent("identity"), token: token, timeout: 5)
                    guard (try? await PlexHTTP.data(for: request)) != nil else { return nil }
                    return (position, url)
                }
            }
            // Away from home the home-network address never answers. Once any address works,
            // give the better ones one more second, then go with what we have.
            group.addTask {
                try? await Task.sleep(for: .seconds(1))
                return (Int.max, URL(string: "about:blank")!)
            }
            var best: (Int, URL)?
            var graceOver = false
            for await result in group {
                guard let result else { continue }
                if result.0 == Int.max {
                    graceOver = true
                } else if best == nil || result.0 < best!.0 {
                    best = result
                }
                if let best, best.0 == 0 || graceOver { group.cancelAll(); return best.1 }
            }
            return best?.1
        }
    }
}
