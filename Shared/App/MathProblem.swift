import Foundation

/// A times problem too hard for a young kid, like 25 × 15. Pass it to get to the grown-up parts.
struct MathProblem: Equatable {
    let a: Int
    let b: Int
    var answer: Int { a * b }

    static func random() -> MathProblem {
        // Two-digit times two-digit, skipping easy round numbers.
        let first = [13, 14, 16, 17, 18, 19, 23, 24, 25, 26, 27, 28].randomElement()!
        let second = [12, 13, 14, 15, 16, 17, 18, 19].randomElement()!
        return MathProblem(a: first, b: second)
    }
}
