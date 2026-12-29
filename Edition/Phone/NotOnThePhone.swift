import SwiftUI

// What the small edition doesn't have. The player and the kids' side ask about it, and the answer is always "none".


extension AppModel {
    /// Only the family's video approvals ask whose passcode it was.
    func parentName(for code: String) -> String? { nil }
}
