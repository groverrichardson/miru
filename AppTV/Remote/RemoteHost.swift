import Foundation
import Network
import Observation
import UIKit

/// What a player on screen hands the remote: how to describe itself, and how to obey.
/// The command handler returns nil when it worked, or a short reason a person can read.
@MainActor
struct RemoteTarget {
    let id = UUID()
    var snapshot: () -> RemoteState
    var perform: (RemoteCommand) async -> String?
}

/// Advertises `_miru._tcp` on the Wi-Fi, pairs phones with a code on screen, sends what's playing,
/// and passes commands to whichever player is showing.
@Observable
@MainActor
final class RemoteHost {
    static let shared = RemoteHost()

    /// The code on screen while a phone is pairing.
    private(set) var pairingCode: String?
    private(set) var pairingPhone: String?

    /// The player on screen. Players set it when they appear and clear it when they leave.
    @ObservationIgnored var target: RemoteTarget?
    /// What to do when nothing is playing: play a title, or tune Live TV. Set by the shells.
    /// Only its command handler is used.
    @ObservationIgnored var idle: RemoteTarget?

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var clients: [ObjectIdentifier: Client] = [:]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var codeExpiry: Task<Void, Never>?
    @ObservationIgnored private var wrongTries = 0

    private final class Client {
        let connection: NWConnection
        var phoneId: String?
        var phoneName = "A phone"
        var welcomed = false
        var lastSent: Data?
        init(_ connection: NWConnection) { self.connection = connection }
    }

    /// This TV's id, made once and kept.
    let tvId: String = {
        if let saved = UserDefaults.standard.string(forKey: "remote.tvId") { return saved }
        let made = UUID().uuidString
        UserDefaults.standard.set(made, forKey: "remote.tvId")
        return made
    }()

    var tvName: String { UIDevice.current.name }

    // MARK: Listening

    func start(model: AppModel) {
        self.model = model
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: RemoteProtocol.parameters())
            let txt = NWTXTRecord(["v": String(RemoteProtocol.version), "id": tvId, "os": "tvos"])
            listener.service = NWListener.Service(name: tvName, type: RemoteProtocol.serviceType, domain: nil, txtRecord: txt)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard case .failed = state else { return }
                Task { @MainActor in self?.restartSoon() }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            restartSoon()
        }
    }

    /// Coming back from the background can leave the listener dead. Starts it again if so.
    func wake() {
        if let listener, listener.state == .ready || listener.state == .setup { return }
        listener?.cancel()
        listener = nil
        if let model { start(model: model) }
    }

    private func restartSoon() {
        listener?.cancel()
        listener = nil
        Task {
            try? await Task.sleep(for: .seconds(3))
            if let model { start(model: model) }
        }
    }

    private func accept(_ connection: NWConnection) {
        let client = Client(connection)
        let key = ObjectIdentifier(connection)
        clients[key] = client
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: Task { @MainActor in self?.drop(key) }
            default: break
            }
        }
        connection.start(queue: .main)
        RemoteProtocol.receive(on: connection, handle: { [weak self] object in
            Task { @MainActor in await self?.handle(object, from: key) }
        }, ended: { [weak self] in
            Task { @MainActor in self?.drop(key) }
        })
        startTicker()
    }

    private func drop(_ key: ObjectIdentifier) {
        guard let client = clients.removeValue(forKey: key) else { return }
        client.connection.cancel()
        // The phone that was pairing left: take the code off the screen.
        if pairingCode != nil, !clients.values.contains(where: { !$0.welcomed && $0.phoneId != nil }) {
            hideCode()
        }
    }

    // MARK: Messages

    private func handle(_ object: [String: Any], from key: ObjectIdentifier) async {
        guard let client = clients[key] else { return }
        let type = object["type"] as? String
        if !client.welcomed {
            switch type {
            case "hello": hello(object, client: client)
            case "pair": pair(object, client: client)
            default: break
            }
            return
        }
        guard type == "command" else {
            if type != "hello" && type != "pair" {
                reply(client, id: object["id"] as? String, error: "Unknown message")
            }
            return
        }
        let id = object["id"] as? String
        guard let command = RemoteCommand(object) else {
            reply(client, id: id, error: "Unknown command")
            return
        }
        let error = await perform(command)
        reply(client, id: id, error: error)
        sendState(force: false)
    }

    private func hello(_ object: [String: Any], client: Client) {
        guard let phoneId = object["phoneId"] as? String, !phoneId.isEmpty else { return }
        client.phoneId = phoneId
        client.phoneName = (object["phoneName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "A phone"
        guard let mine = model?.homeID, (object["home"] as? String) == mine else {
            RemoteProtocol.send(["type": "refused", "reason": "otherHome"], on: client.connection)
            client.connection.cancel()
            return
        }
        if let key = object["key"] as? String, let saved = pairedPhones[phoneId], saved == key {
            welcome(client)
        } else {
            RemoteProtocol.send(["type": "pairNeeded"], on: client.connection)
            showCode(for: client.phoneName)
        }
    }

    private func pair(_ object: [String: Any], client: Client) {
        guard let phoneId = client.phoneId, let code = pairingCode else { return }
        if (object["code"] as? String) == code {
            let key = Self.newKey()
            var phones = pairedPhones
            phones[phoneId] = key
            pairedPhones = phones
            RemoteProtocol.send(["type": "paired", "key": key], on: client.connection)
            hideCode()
            welcome(client)
        } else {
            wrongTries += 1
            if wrongTries >= 5 {
                RemoteProtocol.send(["type": "refused", "reason": "tooManyTries"], on: client.connection)
                hideCode()
                showCode(for: client.phoneName)
            } else {
                RemoteProtocol.send(["type": "refused", "reason": "badCode"], on: client.connection)
            }
        }
    }

    private func welcome(_ client: Client) {
        client.welcomed = true
        RemoteProtocol.send(["type": "welcome", "v": RemoteProtocol.version, "tvId": tvId, "tvName": tvName,
                             "features": [RemoteProtocol.listsFeature]], on: client.connection)
        client.lastSent = nil
        sendState(force: false)
    }

    private func reply(_ client: Client, id: String?, error: String?) {
        var message: [String: Any] = ["type": "result", "ok": error == nil]
        if let id { message["id"] = id }
        if let error { message["message"] = error }
        RemoteProtocol.send(message, on: client.connection)
    }

    // MARK: Pairing code

    private func showCode(for phone: String) {
        pairingPhone = phone
        guard pairingCode == nil else { return }
        pairingCode = String(format: "%04d", Int.random(in: 0...9999))
        wrongTries = 0
        codeExpiry?.cancel()
        codeExpiry = Task {
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            hideCode()
        }
    }

    private func hideCode() {
        codeExpiry?.cancel()
        pairingCode = nil
        pairingPhone = nil
    }

    private static func newKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// phoneId → key, kept in the Keychain.
    private var pairedPhones: [String: String] {
        get {
            guard let text = Keychain.get("remote.phones"), let data = text.data(using: .utf8) else { return [:] }
            return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        }
        set {
            let data = (try? JSONEncoder().encode(newValue)) ?? Data()
            Keychain.set(String(data: data, encoding: .utf8), for: "remote.phones")
        }
    }

    // MARK: State and commands

    /// What the TV is doing, as the phone sees it.
    func currentState() -> RemoteState {
        var state = target?.snapshot() ?? RemoteState()
        if let session = model?.session {
            state.profile = .init(name: session.user.title, kid: session.isKid)
        } else {
            state.profile = nil
        }
        if state.queue.count > 100 { state.queue = Array(state.queue.prefix(100)) }
        return state
    }

    /// A player returns this for a command the shell should handle, like starting something else.
    static let passToShell = "pass-to-shell"

    private func perform(_ command: RemoteCommand) async -> String? {
        guard model?.session != nil else { return "Miru is choosing a profile" }
        if let target {
            let answer = await target.perform(command)
            guard answer == Self.passToShell else { return answer }
        }
        if let idle { return await idle.perform(command) }
        return "Nothing is playing"
    }

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                if self.clients.isEmpty { self.ticker = nil; return }
                self.sendState(force: false)
            }
        }
    }

    private func sendState(force: Bool) {
        let welcomed = clients.values.filter(\.welcomed)
        guard !welcomed.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: currentState().message, options: [.sortedKeys]) else { return }
        for client in welcomed where force || client.lastSent != data {
            client.lastSent = data
            RemoteProtocol.send(data, on: client.connection)
        }
    }

    // MARK: Helpers for the players and shells

    /// Finds a title for the profile on the TV. A kid's rules decide what they can play.
    static func resolve(_ ratingKey: String, session: Session) async -> (item: PlexItem?, error: String?) {
        guard let item = try? await session.api.metadata(ratingKey: ratingKey) else {
            // A kid's Plex account can't even see what their filters hide, so say why in their terms.
            return (nil, session.isKid ? "\(session.user.title) can't watch that" : "Not on the server")
        }
        if session.isKid {
            await session.loadGuards()
            // A collection or playlist is only as allowed as what's in it, which QueueBuilder checks.
            if !item.isList, session.visible([item]).isEmpty { return (nil, "\(session.user.title) can't watch that") }
        }
        return (item, nil)
    }

    /// What to play for a title: an episode and the rest of its show after it, a movie on its own,
    /// or a show, season, collection or playlist from its first unwatched title.
    static func lineUp(_ item: PlexItem, session: Session) async -> [PlexItem] {
        if item.isEpisode, let show = item.grandparentRatingKey {
            let episodes = session.visible((try? await session.api.episodes(showRatingKey: show)) ?? [])
            return [item] + Array(episodes.drop { $0.ratingKey != item.ratingKey }.dropFirst())
        }
        if item.isPlayable { return [item] }
        let all = item.isList
            ? await QueueBuilder.build(from: item, shuffle: false, session: session)
            : await QueueBuilder.build(from: [item], shuffle: false, session: session)
        guard let first = all.firstIndex(where: { !$0.isWatched }) else { return all }
        return Array(all[first...])
    }

    /// What goes in Up Next for a title: itself, or everything this profile may see in a
    /// collection or playlist. Empty when there's nothing to add.
    static func titlesToAdd(_ item: PlexItem, session: Session) async -> [PlexItem] {
        if item.isPlayable { return [item] }
        return item.isList ? await QueueBuilder.build(from: item, shuffle: false, session: session) : []
    }

    static func cantAdd(_ item: PlexItem) -> String {
        item.isList ? "Nothing there to add" : "Only episodes, movies, videos and lists go in Up Next"
    }

    /// Standard handling for the video commands every player shares.
    static func seek(_ engine: PlayerEngine, _ command: RemoteCommand) -> Bool {
        let duration = engine.state.duration
        func clamp(_ seconds: Double) -> Double { max(0, duration > 0 ? min(seconds, duration - 1) : seconds) }
        switch command {
        case .play: engine.play()
        case .pause: engine.pause()
        case .playPause: engine.state.isPlaying ? engine.pause() : engine.play()
        case .seekBy(let step): engine.seek(to: clamp(engine.state.time + step))
        case .seekTo(let seconds): engine.seek(to: clamp(seconds))
        case .startOver: engine.seek(to: 0); engine.play()
        default: return false
        }
        return true
    }

    /// Moves or removes a queue entry. Returns nil when it worked.
    static func edit(_ queue: inout [PlexItem], _ command: RemoteCommand) -> String? {
        switch command {
        case .queueMove(let from, let to):
            guard queue.indices.contains(from), queue.indices.contains(to) else { return "That's not in Up Next" }
            let moving = queue.remove(at: from)
            queue.insert(moving, at: to)
        case .queueRemove(let index):
            guard queue.indices.contains(index) else { return "That's not in Up Next" }
            queue.remove(at: index)
        default: return "Can't do that here"
        }
        return nil
    }
}
