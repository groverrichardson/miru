import Foundation
import Network
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// The family's devices talking straight to each other over the home Wi-Fi while Miru is open, so a change on a
/// parent's phone is on the kids' screens right away. iCloud stays the way for everything else.
///
/// What goes over is the hub's own entries, and the newest one wins like always, so it doesn't matter which road is
/// faster or whether something comes twice. All of it is locked with the family code. A device without it can see that
/// Miru is here, and nothing more.
@MainActor
final class HubLan {
    static let shared = HubLan(store: .shared)
    static let service = "_miruhub._tcp"

    struct Packet: Codable {
        var device: String
        var seen: HubSeen?
        var entries: [HubEntry]?
        /// Asks for an answer with what the other side has now.
        var hello: Bool?
    }

    private final class Peer {
        let connection: NWConnection
        var device: String?
        var ready = false
        init(_ connection: NWConnection) { self.connection = connection }
    }

    #if DEBUG
    static var insideTheMac = ProcessInfo.processInfo.environment["MIRU_DEV_LAN"] == "mac"
    #endif

    private let store: HubStore
    private var family: HubFamily?
    private var role: () -> HubRole = { .shared }
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var found: [String: NWEndpoint] = [:]
    private var again: Task<Void, Never>?

    init(store: HubStore) { self.store = store }

    var isOn: Bool { listener != nil }
    var connected: Int { peers.values.filter(\.ready).count }

    static var kind: String {
        #if os(tvOS)
        "Apple TV"
        #elseif canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        "Mac"
        #endif
    }

    /// While the app is in front. Calling it again is fine.
    func start(family: HubFamily, role: @escaping () -> HubRole) {
        self.role = role
        guard self.family != family || listener == nil else { return tryAll() }
        stop()
        self.family = family
        let tag = String(family.name("lan").prefix(16)), me = store.device
        guard let listener = try? NWListener(using: Self.parameters) else { return retry() }
        listener.service = NWListener.Service(name: "miru-" + me.prefix(12), type: Self.service, domain: nil, txtRecord: NWTXTRecord(["f": tag, "d": me]))
        listener.newConnectionHandler = { [weak self] connection in Task { @MainActor in self?.take(connection) } }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard case .failed = state else { return }
            Task { @MainActor in if let self, let listener, self.listener === listener { self.retry() } }
        }
        listener.start(queue: .main)
        self.listener = listener

        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.service, domain: nil), using: Self.parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            var now: [String: NWEndpoint] = [:]
            for result in results {
                guard case .bonjour(let txt) = result.metadata, txt["f"] == tag, let device = txt["d"], device != me else { continue }
                now[device] = result.endpoint
            }
            Task { @MainActor in
                self?.found = now
                self?.tryAll()
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard case .failed = state else { return }
            Task { @MainActor in if let self, let browser, self.browser === browser { self.retry() } }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        again?.cancel()
        listener?.cancel()
        browser?.cancel()
        (listener, browser) = (nil, nil)
        peers.values.forEach { $0.connection.cancel() }
        peers = [:]
        found = [:]
    }

    private func retry() {
        let (family, role) = (family, role)
        stop()
        guard let family else { return }
        again = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.start(family: family, role: role)
        }
    }

    private static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // Notices a device that went to sleep.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 2
        let parameters = NWParameters(tls: nil, tcp: tcp)
        #if DEBUG
        // Simulators sit behind the Mac's firewall, which swallows what comes in over the Wi-Fi.
        if insideTheMac { parameters.requiredInterfaceType = .loopback }
        #endif
        return parameters
    }

    // MARK: Who's there

    /// One line between any two devices: the one whose id sorts first opens it.
    private func tryAll() {
        for (device, endpoint) in found where store.device < device && !peers.values.contains(where: { $0.device == device }) {
            let peer = Peer(NWConnection(to: endpoint, using: Self.parameters))
            peer.device = device
            take(peer)
        }
    }

    private func take(_ connection: NWConnection) { take(Peer(connection)) }

    private func take(_ peer: Peer) {
        let id = ObjectIdentifier(peer.connection)
        peers[id] = peer
        peer.connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .ready: self?.greet(id)
                case .failed, .cancelled: self?.drop(id)
                default: break
                }
            }
        }
        peer.connection.start(queue: .main)
        read(id, peer.connection)
    }

    private func drop(_ id: ObjectIdentifier) {
        guard let peer = peers.removeValue(forKey: id) else { return }
        peer.connection.cancel()
        guard listener != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.tryAll()
        }
    }

    private func greet(_ id: ObjectIdentifier) {
        guard let peer = peers[id], !peer.ready else { return }
        peer.ready = true
        // Everything, so whatever one of them missed is there within a moment of meeting.
        send(Packet(device: store.device, seen: mySeen(), entries: store.everything, hello: true), to: peer)
    }

    // MARK: What goes over

    /// A change made here, to everybody who's there.
    func tell(_ entries: [HubEntry]) {
        let open = entries.filter { !$0.parentsOnly }
        guard !open.isEmpty else { return }
        for peer in peers.values where peer.ready { send(Packet(device: store.device, seen: mySeen(), entries: open), to: peer) }
    }

    /// Nothing for a parent's phone. It's the one being told.
    private func mySeen() -> HubSeen? {
        switch role() {
        case .parent: nil
        case .kid(let id): HubSeen(kid: id, kind: Self.kind, got: store.newest)
        case .shared: HubSeen(kid: nil, kind: Self.kind, got: store.newest)
        }
    }

    private func got(_ packet: Packet, from id: ObjectIdentifier) {
        guard let peer = peers[id], packet.device != store.device else { return }
        if peers.contains(where: { $0.key != id && $0.value.device == packet.device && $0.value.ready }) { return drop(id) }
        peer.device = packet.device
        if let seen = packet.seen { HubArrivals.shared.answered(packet.device, seen) }
        guard let entries = packet.entries else { return }
        store.merge(entries.filter { !$0.parentsOnly })
        if let mine = mySeen() { send(Packet(device: store.device, seen: mine), to: peer) }
    }

    private func send(_ packet: Packet, to peer: Peer) {
        guard let family, let data = try? JSONEncoder().encode(packet), let box = family.seal(data) else { return }
        var size = UInt32(box.count).bigEndian
        peer.connection.send(content: Data(bytes: &size, count: 4) + box, completion: .contentProcessed { _ in })
    }

    private func read(_ id: ObjectIdentifier, _ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, error in
            guard let head, head.count == 4, error == nil else { Task { @MainActor in self?.drop(id) }; return }
            let size = head.reduce(0) { $0 << 8 | Int($1) }
            // Far more than a family's lists ever take.
            guard size > 0, size < 8_000_000 else { Task { @MainActor in self?.drop(id) }; return }
            connection.receive(minimumIncompleteLength: size, maximumLength: size) { box, _, _, error in
                Task { @MainActor in
                    guard let self, let box, error == nil, let family = self.family, let data = family.open(box),
                          let packet = try? JSONDecoder().decode(Packet.self, from: data) else { self?.drop(id); return }
                    self.got(packet, from: id)
                    self.read(id, connection)
                }
            }
        }
    }
}
