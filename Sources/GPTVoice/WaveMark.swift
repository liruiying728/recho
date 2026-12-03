import AppKit
import SwiftUI

/// Standalone Recho mark for placement next to the app name.
struct WaveMark: View {
    var size: CGFloat = 20

    var body: some View {
        RechoSymbol()
            .fill(AppPalette.dynamic(light: 0x111111, dark: 0xFFFFFF))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct RechoSymbol: Shape {
    // Curves from wiki/assets/recho-logo/recho-symbol.svg in its original coordinate space.
    private static let outline = Path { path in
        path.move(to: CGPoint(x: 34, y: 125))
        path.addCurve(to: CGPoint(x: 47, y: 107), control1: CGPoint(x: 34, y: 116), control2: CGPoint(x: 39, y: 111))
        path.addLine(to: CGPoint(x: 55, y: 103))
        path.addCurve(to: CGPoint(x: 70, y: 112), control1: CGPoint(x: 63, y: 99), control2: CGPoint(x: 70, y: 103))
        path.addLine(to: CGPoint(x: 70, y: 151))
        path.addCurve(to: CGPoint(x: 57, y: 169), control1: CGPoint(x: 70, y: 160), control2: CGPoint(x: 65, y: 165))
        path.addLine(to: CGPoint(x: 49, y: 173))
        path.addCurve(to: CGPoint(x: 34, y: 164), control1: CGPoint(x: 41, y: 177), control2: CGPoint(x: 34, y: 173))
        path.closeSubpath()

        path.move(to: CGPoint(x: 86, y: 76))
        path.addCurve(to: CGPoint(x: 99, y: 58), control1: CGPoint(x: 86, y: 67), control2: CGPoint(x: 91, y: 62))
        path.addLine(to: CGPoint(x: 109, y: 53))
        path.addCurve(to: CGPoint(x: 124, y: 62), control1: CGPoint(x: 117, y: 49), control2: CGPoint(x: 124, y: 53))
        path.addLine(to: CGPoint(x: 124, y: 170))
        path.addCurve(to: CGPoint(x: 111, y: 188), control1: CGPoint(x: 124, y: 179), control2: CGPoint(x: 119, y: 184))
        path.addLine(to: CGPoint(x: 101, y: 193))
        path.addCurve(to: CGPoint(x: 86, y: 184), control1: CGPoint(x: 93, y: 197), control2: CGPoint(x: 86, y: 193))
        path.closeSubpath()

        path.move(to: CGPoint(x: 140, y: 100))
        path.addCurve(to: CGPoint(x: 153, y: 82), control1: CGPoint(x: 140, y: 91), control2: CGPoint(x: 145, y: 86))
        path.addLine(to: CGPoint(x: 163, y: 77))
        path.addCurve(to: CGPoint(x: 178, y: 86), control1: CGPoint(x: 171, y: 73), control2: CGPoint(x: 178, y: 77))
        path.addLine(to: CGPoint(x: 178, y: 153))
        path.addCurve(to: CGPoint(x: 165, y: 171), control1: CGPoint(x: 178, y: 162), control2: CGPoint(x: 173, y: 167))
        path.addLine(to: CGPoint(x: 155, y: 176))
        path.addCurve(to: CGPoint(x: 140, y: 167), control1: CGPoint(x: 147, y: 180), control2: CGPoint(x: 140, y: 176))
        path.closeSubpath()

        path.move(to: CGPoint(x: 194, y: 123))
        path.addCurve(to: CGPoint(x: 205, y: 107), control1: CGPoint(x: 194, y: 115), control2: CGPoint(x: 198, y: 110))
        path.addLine(to: CGPoint(x: 210, y: 104))
        path.addCurve(to: CGPoint(x: 222, y: 112), control1: CGPoint(x: 217, y: 100), control2: CGPoint(x: 222, y: 104))
        path.addLine(to: CGPoint(x: 222, y: 139))
        path.addCurve(to: CGPoint(x: 211, y: 155), control1: CGPoint(x: 222, y: 147), control2: CGPoint(x: 218, y: 152))
        path.addLine(to: CGPoint(x: 206, y: 158))
        path.addCurve(to: CGPoint(x: 194, y: 150), control1: CGPoint(x: 199, y: 162), control2: CGPoint(x: 194, y: 158))
        path.closeSubpath()
    }

    func path(in rect: CGRect) -> Path {
        let bounds = Self.outline.cgPath.boundingBoxOfPath
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        return Self.outline.applying(CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: rect.midX - bounds.midX * scale, ty: rect.midY - bounds.midY * scale
        ))
    }

    enum MenuBadge {
        case recording
        case working
    }

    static let menuBarImage = makeMenuBarImage()
    static let recordingMenuBarImage = makeMenuBarImage(badge: .recording)
    static let workingMenuBarImage = makeMenuBarImage(badge: .working)

    private static func makeMenuBarImage(badge: MenuBadge? = nil) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(RechoSymbol().path(in: rect.insetBy(dx: 1, dy: 1)).cgPath)
            context.fillPath()
            let center = CGPoint(x: rect.maxX - 2.9, y: rect.maxY - 2.9)
            switch badge {
            case .recording:
                context.fillEllipse(in: CGRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4))
            case .working:
                context.setStrokeColor(NSColor.black.cgColor)
                context.setLineWidth(1.15)
                context.setLineCap(.round)
                context.addArc(center: center, radius: 2.05, startAngle: -.pi / 2, endAngle: .pi, clockwise: false)
                context.strokePath()
            case nil:
                break
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Recho"
        return image
    }
}
