import Foundation
import Observation
import SwiftUI

/// The app's side of the clock for games and entertainment. It only exists in the version made for the kids'
/// iPads, because Apple has to allow it first anywhere else. In every other version this does nothing.
@Observable
@MainActor
final class GamesClock {
    static let shared = GamesClock()

    static let exists = false
    var isOn: Bool { false }
    func rulesChanged() {}
    func refresh() {}
    func checkUp(now: Date = Date()) {}
}
