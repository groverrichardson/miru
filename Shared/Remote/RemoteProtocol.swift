import Foundation
import Network

/// The phone-as-remote protocol, shared by the TV (host) and the phone (client).
enum RemoteProtocol {
    static let version = 1
    static let serviceType = "_miru._tcp"
    /// In a TV's `welcome` features when `queueAdd` takes a whole collection or playlist.
    static let listsFeature = "lists"

    /// TCP with WebSocket on top, the same for listening and connecting.
    static func parameters() -> NWParameters {
        let parameters = NWParameters.tcp
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        parameters.includePeerToPeer = false
        return parameters
    }

    /// Sends one JSON object as one text frame.
    static func send(_ object: [String: Any], on connection: NWConnection) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        send(data, on: connection)
    }

    static func send(_ data: Data, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "miru", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    /// Reads frames until the connection ends. `handle` gets each JSON object; `ended` runs once.
    static func receive(on connection: NWConnection, handle: @escaping ([String: Any]) -> Void, ended: @escaping () -> Void) {
        connection.receiveMessage { data, _, _, error in
            if let data, !data.isEmpty,
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                handle(object)
            }
            if error != nil || connection.state == .cancelled {
                ended()
            } else {
                receive(on: connection, handle: handle, ended: ended)
            }
        }
    }
}

/// One title, as the TV describes it to the phone.
struct RemoteItem: Codable, Hashable, Identifiable {
    var ratingKey: String
    var title: String
    var subtitle: String?
    var thumb: String?
    var id: String { ratingKey }

    init(ratingKey: String, title: String, subtitle: String?, thumb: String?) {
        self.ratingKey = ratingKey
        self.title = title
        self.subtitle = subtitle
        self.thumb = thumb
    }

    init(_ item: PlexItem) {
        ratingKey = item.ratingKey
        if item.isEpisode {
            title = item.grandparentTitle ?? item.title
            var parts: [String] = []
            if let season = item.parentIndex, let episode = item.index { parts.append("S\(season) · E\(episode)") }
            parts.append(item.title)
            subtitle = parts.joined(separator: " · ")
            thumb = item.grandparentThumb ?? item.thumb
        } else {
            title = item.title
            subtitle = item.year.map(String.init) ?? item.studio
            thumb = item.thumb
        }
    }
}

struct RemoteChannel: Codable, Hashable, Identifiable {
    var id: String
    var number: Int
    var name: String
}

/// What the TV is doing right now.
struct RemoteState: Codable, Equatable {
    struct Profile: Codable, Equatable {
        var name: String
        var kid: Bool
    }
    enum Mode: String, Codable { case idle, video, live }

    var profile: Profile?
    var mode: Mode = .idle
    var item: RemoteItem?
    var position: Int = 0
    var duration: Int = 0
    var playing = false
    var queue: [RemoteItem] = []
    var channel: RemoteChannel?
    var channels: [RemoteChannel] = []

    init() {}

    // Missing fields fall back, so either side can add fields later.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try? c.decodeIfPresent(Profile.self, forKey: .profile)
        mode = (try? c.decodeIfPresent(Mode.self, forKey: .mode)) ?? .idle
        item = try? c.decodeIfPresent(RemoteItem.self, forKey: .item)
        position = (try? c.decodeIfPresent(Int.self, forKey: .position)) ?? 0
        duration = (try? c.decodeIfPresent(Int.self, forKey: .duration)) ?? 0
        playing = (try? c.decodeIfPresent(Bool.self, forKey: .playing)) ?? false
        queue = (try? c.decodeIfPresent([RemoteItem].self, forKey: .queue)) ?? []
        channel = try? c.decodeIfPresent(RemoteChannel.self, forKey: .channel)
        channels = (try? c.decodeIfPresent([RemoteChannel].self, forKey: .channels)) ?? []
    }
}

/// What the phone asks the TV to do.
enum RemoteCommand: Equatable {
    case play, pause, playPause
    case seekBy(Double)
    case seekTo(Double)
    case startOver, next, stop
    case channelUp, channelDown
    case tune(String)
    case playItem(String)
    case queueAdd(String, next: Bool)
    case queueMove(from: Int, to: Int)
    case queueRemove(Int)

    var fields: [String: Any] {
        switch self {
        case .play: return ["action": "play"]
        case .pause: return ["action": "pause"]
        case .playPause: return ["action": "playPause"]
        case .seekBy(let seconds): return ["action": "seekBy", "seconds": seconds]
        case .seekTo(let seconds): return ["action": "seekTo", "seconds": seconds]
        case .startOver: return ["action": "startOver"]
        case .next: return ["action": "next"]
        case .stop: return ["action": "stop"]
        case .channelUp: return ["action": "channelUp"]
        case .channelDown: return ["action": "channelDown"]
        case .tune(let id): return ["action": "tune", "channelId": id]
        case .playItem(let key): return ["action": "playItem", "ratingKey": key]
        case .queueAdd(let key, let next): return ["action": "queueAdd", "ratingKey": key, "next": next]
        case .queueMove(let from, let to): return ["action": "queueMove", "from": from, "to": to]
        case .queueRemove(let index): return ["action": "queueRemove", "index": index]
        }
    }

    init?(_ object: [String: Any]) {
        func number(_ key: String) -> Double? { (object[key] as? NSNumber)?.doubleValue }
        func string(_ key: String) -> String? { object[key] as? String }
        switch object["action"] as? String {
        case "play": self = .play
        case "pause": self = .pause
        case "playPause": self = .playPause
        case "seekBy": guard let s = number("seconds") else { return nil }; self = .seekBy(s)
        case "seekTo": guard let s = number("seconds") else { return nil }; self = .seekTo(s)
        case "startOver": self = .startOver
        case "next": self = .next
        case "stop": self = .stop
        case "channelUp": self = .channelUp
        case "channelDown": self = .channelDown
        case "tune": guard let id = string("channelId") else { return nil }; self = .tune(id)
        case "playItem": guard let key = string("ratingKey") else { return nil }; self = .playItem(key)
        case "queueAdd":
            guard let key = string("ratingKey") else { return nil }
            self = .queueAdd(key, next: (object["next"] as? Bool) ?? false)
        case "queueMove":
            guard let from = number("from"), let to = number("to") else { return nil }
            self = .queueMove(from: Int(from), to: Int(to))
        case "queueRemove": guard let i = number("index") else { return nil }; self = .queueRemove(Int(i))
        default: return nil
        }
    }
}

extension RemoteState {
    /// The state as the JSON object the protocol sends, with `type` set.
    var message: [String: Any] {
        guard let data = try? JSONEncoder().encode(self),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ["type": "state"] }
        object["type"] = "state"
        if object["item"] == nil { object["item"] = NSNull() }
        if object["channel"] == nil { object["channel"] = NSNull() }
        if object["profile"] == nil { object["profile"] = NSNull() }
        return object
    }

    init?(message object: [String: Any]) {
        var copy = object
        copy.removeValue(forKey: "type")
        for (key, value) in copy where value is NSNull { copy.removeValue(forKey: key) }
        guard let data = try? JSONSerialization.data(withJSONObject: copy),
              let state = try? JSONDecoder().decode(RemoteState.self, from: data) else { return nil }
        self = state
    }
}

extension AppModel {
    /// The Plex home this app belongs to: the owner's user id. Phones must match it to use the remote.
    var homeID: String? { users.first(where: \.admin)?.uuid }
}
