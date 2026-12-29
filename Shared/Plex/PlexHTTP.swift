import Foundation
import UIKit

enum PlexError: LocalizedError {
    case badStatus(Int)
    case noServer
    case wrongPin
    case notSignedIn
    /// The answer came, but part of it couldn't be read.
    case damaged

    var errorDescription: String? {
        switch self {
        case .badStatus(let code): return "Plex answered with an error (\(code))."
        case .noServer: return "Couldn't reach your Plex server."
        case .wrongPin: return "That PIN didn't work."
        case .notSignedIn: return "Not signed in to Plex."
        case .damaged: return "Plex sent something Miru couldn't read."
        }
    }
}

/// Identity this app presents to Plex. The client id is made once and kept.
enum PlexClientInfo {
    static let product = Edition.name

    static let clientIdentifier: String = {
        let key = "plex.clientIdentifier"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }()

    /// Plex lists it with the family's devices, so it also says which build this is and whether the device can listen
    /// for captions (1) or not (0): "0.1.0.202612261300.1".
    static let version: String = {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "0.1.0").\((info?["CFBundleVersion"] as? String ?? "1").replacingOccurrences(of: ".", with: "")).\(SpeechEar.mayListen ? 1 : 0)"
    }()

    private static var platform: String {
        #if os(tvOS)
        "tvOS"
        #else
        "iOS"
        #endif
    }

    static var headers: [String: String] {
        [
            "Accept": "application/json",
            "X-Plex-Product": product,
            "X-Plex-Version": version,
            "X-Plex-Client-Identifier": clientIdentifier,
            "X-Plex-Platform": platform,
            "X-Plex-Device": UIDevice.current.model,
            "X-Plex-Device-Name": UIDevice.current.name,
        ]
    }
}

struct PlexHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = false
        #if DEBUG
        // Tests answer for Plex themselves.
        if let stand = NSClassFromString("PlexStandIn") { config.protocolClasses = [stand] + (config.protocolClasses ?? []) }
        #endif
        return URLSession(configuration: config)
    }()

    /// For trying the app with a stand-in Plex server: anything meant for plex.tv goes to it instead. Test builds only.
    static func standIn(_ url: URL) -> URL {
        if Sample.isOn { return url }
        #if DEBUG
        if let base = ProcessInfo.processInfo.environment["MIRU_DEV_PLEX"], let host = url.host(), host.hasSuffix("plex.tv"),
           let moved = URL(string: base + "/" + host + url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?" + $0 } ?? "")) { return moved }
        #endif
        return url
    }

    static func request(
        _ url: URL,
        method: String = "GET",
        token: String?,
        timeout: TimeInterval? = nil
    ) -> URLRequest {
        var request = URLRequest(url: standIn(url))
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        for (name, value) in PlexClientInfo.headers { request.setValue(value, forHTTPHeaderField: name) }
        if let token { request.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
        return request
    }

    @discardableResult
    static func data(for request: URLRequest) async throws -> Data {
        if Sample.isOn { return try Sample.answer(request) }
        // Something still running from a look around that just ended. It never goes out.
        if request.value(forHTTPHeaderField: "X-Plex-Token")?.hasPrefix("sample-") == true { throw PlexError.noServer }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw PlexError.badStatus(status) }
        return data
    }

    static func json<T: Decodable>(_ type: T.Type, for request: URLRequest) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await data(for: request))
    }
}
