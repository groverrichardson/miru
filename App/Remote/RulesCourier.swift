import Foundation
import Network

/// One quick visit to a TV: says hello with the saved key, hands over the settings and waits to hear they're in.
/// remote-protocol.md, "rulesHave".
@MainActor
enum RulesCourier {
    static func bring(_ message: [String: Any], hello: [String: Any], to endpoint: NWEndpoint,
                      url: @escaping (NWEndpoint.Host, NWEndpoint.Port) -> URL?) async -> Bool {
        guard let address = await address(of: endpoint, url: url) else { return false }
        let connection = NWConnection(to: .url(address), using: RemoteProtocol.parameters())
        defer { connection.cancel() }
        var done: Bool?
        connection.stateUpdateHandler = { state in
            Task { @MainActor in
                switch state {
                case .ready: RemoteProtocol.send(hello, on: connection)
                case .failed, .cancelled, .waiting: if done == nil { done = false }
                default: break
                }
            }
        }
        RemoteProtocol.receive(on: connection, handle: { object in
            Task { @MainActor in
                switch object["type"] as? String {
                case "welcome":
                    guard (object["features"] as? [String] ?? []).contains("rules") else { done = false; return }
                    RemoteProtocol.send(message, on: connection)
                case "rulesHave": done = true
                case "pairNeeded", "refused": done = false
                default: break
                }
            }
        }, ended: { Task { @MainActor in if done == nil { done = false } } })
        connection.start(queue: .main)
        for _ in 0..<50 where done == nil { try? await Task.sleep(for: .milliseconds(100)) }
        return done ?? false
    }

    /// Bonjour names the TV, a plain knock finds its address (see RemoteClient.connect).
    private static func address(of endpoint: NWEndpoint, url: @escaping (NWEndpoint.Host, NWEndpoint.Port) -> URL?) async -> URL? {
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let probe = NWConnection(to: endpoint, using: parameters)
        defer { probe.cancel() }
        probe.start(queue: .main)
        for _ in 0..<30 {
            if case .ready = probe.state, case .hostPort(let host, let port)? = probe.currentPath?.remoteEndpoint { return url(host, port) }
            if case .failed = probe.state { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}
