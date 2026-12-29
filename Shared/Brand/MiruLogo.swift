import SwiftUI

/// The Miru logo as drawing instructions, in the coordinates of the logo file (the symbol sits
/// around x 147...324, the wordmark around x 343...853, both around y 76...263).
/// Colors are "Night and gold": the kids' night-sky indigo with the gold both sides share.
enum MiruLogo {
    /// Middle of the play-button symbol; it scales and presses around this point.
    static let symbolCenter = CGPoint(x: 235.5, y: 169.4)
    /// Middle of the whole lockup (symbol plus wordmark).
    static let lockupCenter = CGPoint(x: 500.2, y: 169.4)
    /// How far right the symbol moves to sit in the middle of the lockup.
    static let centerShift: CGFloat = 264.7

    static let playShape = Path(svg: "M147.5 118.2 C147.5 94.2 166.1 76 188.8 75.8 C198.3 75.7 204.9 78.4 213.8 83.7 L305.6 137.9 C317.3 144.9 323.6 154.7 323.6 167.9 C323.6 181 316.3 190 304.8 197.2 L211.1 253.6 C194.8 263.3 180.2 263 166.4 254 C153.5 245.6 147.5 232.8 147.5 217.1 Z")
    static let backdrop = Path(CGRect(x: 140, y: 69, width: 191, height: 198))
    static let adultHead = Path(ellipseIn: CGRect(x: 187.3, y: 103.6, width: 41, height: 41))
    static let adultBody = Path(svg: "M162.8 209 V189.7 C162.8 164.9 183.1 144.7 207.8 144.7 C232.6 144.7 252.8 164.9 252.8 189.7 V209 Z")
    static let wave = Path(svg: "M143 205.8 C166.2 212.5 186 194.6 210.4 178.4 C239.1 159.3 268.4 139.7 295 141.6 C311 141.9 325 149.6 331 159.4 L331 271 H143 Z")
    static let childHead = Path(svg: "M269.8 171.2 C270.3 176 268.7 179.9 265.7 182.3 C268.5 185.7 270 189.3 270 193.3 C270 203.4 261.3 210.6 250.9 210.6 C240 210.6 231.3 202.8 231.3 192.1 C231.3 181.7 239.5 173.4 250.4 173.4 C257.5 173.4 263.8 176.7 269.8 171.2 Z")
    static let childBody = Path(svg: "M214.1 256 V243.5 C214.1 224.2 230.1 208.7 250.7 208.7 C270.5 208.7 287 224.2 287 243.5 V256 Z")
    /// The slanted bar of light that sweeps across the symbol. Starts just left of it.
    static let shine = Path(svg: "M60 40 L120 40 L50 300 L-10 300 Z")

    /// M, I, R, U.
    static let letters: [Path] = [
        Path(svg: "M343.6 121.1 C343.6 110.4 351.5 102.3 362.1 102.3 C369.6 102.3 375.3 105.8 380.3 111.7 L424.5 163.1 L468.4 111.6 C473.3 105.8 479.2 102.3 486.5 102.3 C497 102.3 504.8 110.4 504.8 121.1 V224 C504.8 234.4 497 242.4 486.5 242.4 C476 242.4 467.8 234.5 467.8 224 V164.5 L438.2 200.5 C434.8 204.7 430.1 207.3 424.5 207.3 C418.8 207.3 414 204.8 410.5 200.5 L380.4 164.6 V224 C380.4 234.5 372.4 242.4 362 242.4 C351.5 242.4 343.6 234.5 343.6 224 Z"),
        Path(roundedRect: CGRect(x: 525.6, y: 102.3, width: 37, height: 140.1), cornerRadius: 18.5),
        Path(svg: "M583.9 121 C583.9 110.1 591.7 102.3 602.5 102.3 H651.9 C681.7 102.3 704.2 119.9 704.2 146.6 C704.2 166 692.2 180.4 673.1 187 L698.4 211.4 C706.8 219.6 706.1 231.3 698.6 238 C691.3 244.5 680.8 244.4 673.7 237.4 L630.2 193 H621 V224 C621 234.5 613 242.4 602.5 242.4 C591.9 242.4 583.9 234.5 583.9 224 Z M621 132.8 V162.7 H649.5 C659.2 162.7 666.2 157.1 666.2 147.7 C666.2 138.4 659.2 132.8 649.5 132.8 Z"),
        Path(svg: "M719.3 120.3 C719.3 109.8 727.3 101.6 737.7 101.6 C748.3 101.6 756.1 109.8 756.1 120.3 V177.5 C756.1 196.8 767.1 208.4 785.9 208.4 C804.5 208.4 816.1 196.8 816.1 177.5 V120.3 C816.1 109.8 823.9 101.6 834.5 101.6 C845 101.6 852.9 109.8 852.9 120.3 V178.9 C852.9 219 826.7 242.7 785.9 242.7 C745.3 242.7 719.3 219 719.3 178.9 Z"),
    ]

    // MARK: Colors

    /// The same color, with whatever gold is in it swapped for the edition's own color. The icons are made with the same
    /// sum. Blues and whites have no gold in them, so they stay.
    static func marked(_ hex: UInt32, as mark: UInt32? = Edition.markColor) -> UInt32 {
        guard let mark else { return hex }
        func parts(_ color: UInt32) -> [Double] { [16, 8, 0].map { Double((color >> $0) & 0xFF) } }
        let color = parts(hex), gold = parts(0xFFC42E), new = parts(mark)
        let warm = max(0, color[0] - color[2]) / (gold[0] - gold[2])
        return (0..<3).reduce(0) { sum, i in
            sum << 8 | UInt32(min(255, max(0, color[i] + warm * (new[i] - gold[i]))).rounded())
        }
    }
    /// The bright line that runs around the outline while something loads.
    static let line = Color(hex: marked(0xFFC42E))

    private static func stops(_ pairs: [(UInt32, CGFloat)]) -> Gradient {
        Gradient(stops: pairs.map { .init(color: Color(hex: marked($0.0)), location: $0.1) })
    }

    static let indigo = stops([(0x17175A, 0), (0x252585, 0.47), (0x3B3BB8, 0.78), (0x5A5AE6, 1)])
    static let gold = stops([(0xD9781F, 0), (0xF2B544, 0.42), (0xFFC42E, 0.76), (0xFFE58A, 1)])
    static let adultHeadColors = stops([(0xFFFFFF, 0), (0xEEF0FF, 0.42), (0xB9C0FF, 1)])
    static let adultBodyColors = stops([(0xE3E6FF, 0), (0xA3A9EE, 0.36), (0x4A4AB0, 0.76), (0x17174D, 1)])
    static let childHeadColors = stops([(0xFFFCED, 0), (0xFFF0CE, 0.5), (0xFDD589, 1)])
    static let childBodyColors = stops([(0xFFF0CA, 0), (0xFFD36F, 0.48), (0xF2A12A, 1)])
    static let wordColors = stops([(0xFFFFFF, 0), (0xF3F2FF, 0.48), (0xDCDBF7, 1)])
    static let glow = Gradient(stops: [
        .init(color: Color(hex: 0x8B96FF), location: 0),
        .init(color: Color(hex: 0x4B4BD6).opacity(0.95), location: 0.43),
        .init(color: Color(hex: 0x2A2A8C).opacity(0), location: 1),
    ])
    static let shineColors = Gradient(stops: [
        .init(color: .white.opacity(0), location: 0),
        .init(color: .white.opacity(0.5), location: 0.5),
        .init(color: .white.opacity(0), location: 1),
    ])

    static var indigoShading: GraphicsContext.Shading {
        .linearGradient(indigo, startPoint: CGPoint(x: 160, y: 195), endPoint: CGPoint(x: 226, y: 84))
    }
    static var goldShading: GraphicsContext.Shading {
        .linearGradient(gold, startPoint: CGPoint(x: 179, y: 260), endPoint: CGPoint(x: 254, y: 117))
    }
    static var wordShading: GraphicsContext.Shading {
        .linearGradient(wordColors, startPoint: CGPoint(x: 370, y: 101), endPoint: CGPoint(x: 408, y: 244))
    }
    /// A gradient laid across a shape's own box, the way the logo file describes the people.
    static func boxShading(_ gradient: Gradient, box: CGRect, from: UnitPoint, to: UnitPoint) -> GraphicsContext.Shading {
        .linearGradient(
            gradient,
            startPoint: CGPoint(x: box.minX + box.width * from.x, y: box.minY + box.height * from.y),
            endPoint: CGPoint(x: box.minX + box.width * to.x, y: box.minY + box.height * to.y)
        )
    }
}

extension Path {
    /// Reads the handful of path commands the logo file uses: M, L, H, V, C and Z, all absolute.
    init(svg: String) {
        var path = Path()
        var numbers: [CGFloat] = []
        var command: Character = " "
        var current = CGPoint.zero
        var token = ""

        func flushToken() {
            if let value = Double(token) { numbers.append(CGFloat(value)) }
            token = ""
        }
        func run() {
            switch command {
            case "M":
                while numbers.count >= 2 {
                    current = CGPoint(x: numbers[0], y: numbers[1]); numbers.removeFirst(2)
                    path.move(to: current)
                }
            case "L":
                while numbers.count >= 2 {
                    current = CGPoint(x: numbers[0], y: numbers[1]); numbers.removeFirst(2)
                    path.addLine(to: current)
                }
            case "H":
                while let x = numbers.first {
                    current.x = x; numbers.removeFirst()
                    path.addLine(to: current)
                }
            case "V":
                while let y = numbers.first {
                    current.y = y; numbers.removeFirst()
                    path.addLine(to: current)
                }
            case "C":
                while numbers.count >= 6 {
                    let end = CGPoint(x: numbers[4], y: numbers[5])
                    path.addCurve(to: end, control1: CGPoint(x: numbers[0], y: numbers[1]), control2: CGPoint(x: numbers[2], y: numbers[3]))
                    current = end; numbers.removeFirst(6)
                }
            case "Z":
                path.closeSubpath()
            default:
                break
            }
            numbers.removeAll()
        }

        for character in svg {
            if character.isLetter {
                flushToken(); run()
                command = character
            } else if character == " " || character == "," {
                flushToken()
            } else {
                token.append(character)
            }
        }
        flushToken(); run()
        self = path
    }
}
