import SwiftUI

/// The tabs' pictures, drawn as whole images because the tab bar would turn plain symbols gray.
@MainActor
enum TVTabPicture {
    private static let size: CGFloat = 60

    /// A ring in its color, filled when it's the one that's open. The same as the iPad's buttons.
    static func tab(_ symbol: String, _ color: Color, selected: Bool) -> Image {
        draw { rect in
            let paint = UIColor(color)
            (selected ? paint : paint.withAlphaComponent(0.28)).setFill()
            UIBezierPath(ovalIn: rect).fill()
            if !selected {
                paint.setStroke()
                let ring = UIBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
                ring.lineWidth = 4
                ring.stroke()
            }
            glyph(symbol, selected ? UIColor(Color.ink) : .white, in: rect)
        }
    }

    /// The talk button, coral to grape with a white ring.
    static var mic: Image {
        draw { rect in
            circle(rect) { context in
                let colors = [UIColor(Color.coral).cgColor, UIColor(Color.grape).cgColor] as CFArray
                guard let blend = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
                context.drawLinearGradient(blend, start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
            }
            ring(rect)
            glyph("mic.fill", .white, in: rect)
        }
    }

    static func face(_ photo: UIImage?, name: String, lock: Bool) -> Image {
        draw { rect in
            circle(rect) { context in
                if let photo {
                    let scale = max(rect.width / photo.size.width, rect.height / photo.size.height)
                    let fit = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
                    photo.draw(in: CGRect(x: rect.midX - fit.width / 2, y: rect.midY - fit.height / 2, width: fit.width, height: fit.height))
                } else {
                    UIColor(Color.grape).setFill()
                    context.fill(rect)
                    let letter = NSAttributedString(string: String(name.prefix(1)), attributes: [.font: UIFont.systemFont(ofSize: 30, weight: .heavy), .foregroundColor: UIColor(Color.ink)])
                    let box = letter.size()
                    letter.draw(at: CGPoint(x: rect.midX - box.width / 2, y: rect.midY - box.height / 2))
                }
            }
            ring(rect)
            guard lock else { return }
            let badge = CGRect(x: rect.maxX - 24, y: rect.maxY - 24, width: 24, height: 24)
            UIColor(Color.sunshine).setFill()
            UIBezierPath(ovalIn: badge).fill()
            glyph("lock.fill", UIColor(Color.ink), in: badge)
        }
    }

    private static func ring(_ rect: CGRect) {
        UIColor.white.setStroke()
        let line = UIBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
        line.lineWidth = 3
        line.stroke()
    }

    private static func circle(_ rect: CGRect, _ inside: (CGContext) -> Void) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        UIBezierPath(ovalIn: rect).addClip()
        inside(context)
        context.restoreGState()
    }

    private static func glyph(_ symbol: String, _ color: UIColor, in rect: CGRect) {
        let look = UIImage.SymbolConfiguration(pointSize: rect.width * 0.44, weight: .heavy)
        guard let image = UIImage(systemName: symbol, withConfiguration: look)?.withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        image.draw(at: CGPoint(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2))
    }

    private static func draw(_ paint: @escaping (CGRect) -> Void) -> Image {
        let whole = CGRect(x: 0, y: 0, width: size, height: size)
        let made = UIGraphicsImageRenderer(size: whole.size).image { _ in paint(whole) }
        return Image(uiImage: made.withRenderingMode(.alwaysOriginal)).renderingMode(.original)
    }
}
