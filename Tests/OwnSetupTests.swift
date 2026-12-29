import XCTest
@testable import Miru

/// What a family puts in themselves: the server's address, the podcast key and podcasts by address.
final class OwnSetupTests: XCTestCase {
    func testAnAddressCanBeTypedTheShortWay() {
        XCTAssertEqual(OwnSetup.address("nas")?.absoluteString, "http://nas:32400")
        XCTAssertEqual(OwnSetup.address(" nas:1234 ")?.absoluteString, "http://nas:1234")
        XCTAssertEqual(OwnSetup.address("http://nas.local:32400/web/index.html?a=b#c")?.absoluteString, "http://nas.local:32400")
        XCTAssertEqual(OwnSetup.address("https://plex.example.org")?.absoluteString, "https://plex.example.org")
        for bad in ["", "   ", "ftp://nas", "http://"] { XCTAssertNil(OwnSetup.address(bad), bad) }
    }

    func testPodcastIndexGetsTheKeyTheTimeAndTheLock() {
        let headers = PodcastDirectory.headers(PodcastKeys(key: "KEY", secret: "SECRET"), at: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(headers["X-Auth-Key"], "KEY")
        XCTAssertEqual(headers["X-Auth-Date"], "1700000000")
        // The SHA-1 of "KEYSECRET1700000000".
        XCTAssertEqual(headers["Authorization"], "5f8983664e541a83aaae7f3a47f1957fbca48aec")
        XCTAssertFalse(headers.values.contains { $0.contains("SECRET") })
    }

    private func feed(_ json: String) throws -> PodcastDirectory.Feed { try JSONDecoder().decode(PodcastDirectory.Feed.self, from: Data(json.utf8)) }

    func testOnlyCleanKidsShowsAreForKids() throws {
        let kids = try feed(#"{"id":1,"title":"Moon Stories","url":"https://example.org/a","explicit":false,"categories":{"16":"Kids","17":"Family"}}"#)
        XCTAssertTrue(PodcastDirectory.isForKids(kids))
        XCTAssertEqual(PodcastDirectory.show(kids)?.id, "1")
        XCTAssertFalse(PodcastDirectory.isForKids(try feed(#"{"id":2,"title":"News","url":"https://example.org/b","explicit":false,"categories":{"55":"News"}}"#)))
        XCTAssertFalse(PodcastDirectory.isForKids(try feed(#"{"id":3,"title":"Tired Parents","url":"https://example.org/c","explicit":false,"categories":{"16":"Kids","20":"Parenting"}}"#)))
        let explicit = try feed(#"{"id":4,"title":"Loud","url":"https://example.org/d","explicit":true,"categories":{"16":"Kids"}}"#)
        XCTAssertFalse(PodcastDirectory.isForKids(explicit))
        XCTAssertNil(PodcastDirectory.show(explicit))
        XCTAssertFalse(PodcastDirectory.isForKids(try feed(#"{"id":5,"title":"Nothing said","categories":null}"#)))
    }

    func testAPodcastFromItsOwnAddress() throws {
        let url = URL(string: "https://example.org/feed")!
        func rss(_ explicit: String) -> Data {
            Data("""
            <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>Moon Stories</title><itunes:author>Pip</itunes:author>
            <itunes:explicit>\(explicit)</itunes:explicit><itunes:image href="https://example.org/moon.jpg"/><image><title>Not this one</title></image>
            <item><title>Episode one</title></item></channel></rss>
            """.utf8)
        }
        let show = try XCTUnwrap(PodcastAddress.read(rss("false"), url: url))
        XCTAssertEqual([show.title, show.author, show.artwork, show.feedURL], ["Moon Stories", "Pip", "https://example.org/moon.jpg", "https://example.org/feed"])
        XCTAssertEqual(show.id, PodcastAddress.read(rss("no"), url: url)?.id, "the same address is the same show")
        XCTAssertNil(PodcastAddress.read(rss("true"), url: url))
        XCTAssertNil(PodcastAddress.read(Data("<html><title>A page</title></html>".utf8), url: url))
    }
}
