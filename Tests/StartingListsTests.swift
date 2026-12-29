import XCTest
@testable import Miru

/// The lists a new family starts with.
@MainActor
final class StartingListsTests: XCTestCase {
    private let mia = HubKid(id: "kid-1", name: "Mia")
    private func store() -> HubStore {
        let store = HubStore(fileURL: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString), device: "test")
        store.setKids([mia])
        return store
    }

    func testWhatAKidAddsShowsUp() {
        for list in ["homework", "extra"] {
            let store = store(), now = store.moment
            store.setTask(HubTask(id: "mine", listID: list, title: "Mine", picture: "⭐️", kids: [mia.id], once: true, from: store.today, addedBy: mia.id))
            XCTAssertTrue(store.plan.sections(for: mia.id, now).contains { $0.tasks.contains { $0.id == "mine" } }, "nothing shows for \(list)")
        }
    }

    func testEveryChoreHasAListAndEveryTimeAChore() {
        let lists = Set(HubDefaults.lists(for: [mia]).map(\.id)), chores = Set(HubDefaults.tasks.map(\.id))
        XCTAssertTrue(HubDefaults.tasks.allSatisfy { lists.contains($0.listID) })
        XCTAssertEqual(Set(HubDefaults.choreTimes.keys), chores)
        XCTAssertEqual(HubDefaults.tasks.first { $0.id == HubDefaults.storyTask }?.title, "Read a story")
    }

    func testEmptyListsStayOutOfTheWay() {
        XCTAssertFalse(store().plan.sections(for: mia.id, store().moment).contains { $0.tasks.isEmpty })
    }
}
