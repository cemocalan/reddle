import AppKit
import SwiftUI
import QuartzCore

/// AppKit colours resolve at draw time. Re-resolve CGColors on appearance changes.
enum Tokens {
    struct Swatch {
        let ns: NSColor
        var color: Color { Color(nsColor: ns) }

        init(_ light: UInt32, _ dark: UInt32? = nil, alpha: CGFloat = 1) {
            ns = NSColor(name: nil) { appearance in
                let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark ?? light : light
                return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                               green: CGFloat((rgb >> 8) & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: alpha)
            }
        }
    }

    static let desk = Swatch(0xedeff1, 0x232528)
    static let surface = Swatch(0xfcfcfd, 0x303236)
    static let raised = Swatch(0xffffff, 0x393b40)
    static let inset = Swatch(0xe9ebee, 0x242629)
    static let line = Swatch(0xd7dade, 0x484b50)
    static let rule = Swatch(0xe6e8eb, 0x43464b)
    static let ink = Swatch(0x23262b, 0xf2f3f5)
    static let subtle = Swatch(0x60646b, 0xb9bdc5)
    static let muted = Swatch(0x858b94, 0x959ba5)
    static let hover = Swatch(0x161c26, 0xffffff, alpha: 0.065)
    static let pressed = Swatch(0x161c26, 0xffffff, alpha: 0.12)
    static let accent = Swatch(0xbc2140, 0xff8998)
    static let tint = Swatch(0xfce6ea, 0x5a333e)
    static let good = Swatch(0x147056, 0x7adab6)
    static let pending = Swatch(0x8d590a, 0xefbc70)
    static let focus = Swatch(0x2165be, 0x86bdff)
    static let dot = Swatch(0xcdd1d6, 0x3e4145)
    static let mark = Swatch(0xf42a49)
    static let pin = Swatch(0xcc1738)
    static let halo = Swatch(0xffffff)
    static let edge = Swatch(0x15191e, alpha: 0.53)

    enum Space {
        static let xxs: CGFloat = 4, xs: CGFloat = 8, sm: CGFloat = 12, md: CGFloat = 16
        static let lg: CGFloat = 20, xl: CGFloat = 24, xxl: CGFloat = 32, huge: CGFloat = 48
    }
    enum Radius {
        static let small: CGFloat = 5, control: CGFloat = 7, dock: CGFloat = 12, sheet: CGFloat = 16
    }
    enum Layout {
        static let bar: CGFloat = 52, rail: CGFloat = 44, panel: CGFloat = 312, hit: CGFloat = 32
        static let minimum = CGSize(width: 1000, height: 680)
    }
    struct Face {
        let ns: NSFont
        let lineHeight: CGFloat
        var font: Font { Font(ns) }

        init(_ size: CGFloat, _ height: CGFloat, _ weight: NSFont.Weight, digits: Bool = false) {
            ns = digits ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
                        : .systemFont(ofSize: size, weight: weight)
            lineHeight = height
        }
    }
    static let caption = Face(11, 14, .medium)
    static let label = Face(12, 16, .medium)
    static let body = Face(13, 18, .regular)
    static let control = Face(13, 18, .medium)
    static let title = Face(15, 20, .semibold)
    static let heading = Face(20, 26, .semibold)
    static let counter = Face(12, 16, .medium, digits: true)

    struct Shadow {
        let tint: Swatch
        let radius: CGFloat
        let y: CGFloat
        init(_ rgb: UInt32, _ alpha: CGFloat, _ radius: CGFloat, _ y: CGFloat) {
            tint = Swatch(rgb, alpha: alpha)
            self.radius = radius
            self.y = y
        }
    }
    static let mediaShadow = [Shadow(0x131823, 0.04, 4, 3), Shadow(0x131823, 0.055, 16, 12)]
    static let dockShadow = [Shadow(0x10161e, 0.035, 1.5, 2), Shadow(0x10161e, 0.047, 7, 5)]
    static let sheetShadow = [Shadow(0x0d1015, 0.075, 4, 3), Shadow(0x0d1015, 0.133, 24, 16)]

    struct Motion {
        let duration: TimeInterval
        let x1, y1, x2, y2: Float
        init(_ duration: TimeInterval, camera: Bool = false) {
            self.duration = duration
            (x1, y1, x2, y2) = camera ? (0.35, 0, 0.16, 1) : (0.2, 0.75, 0.25, 1)
        }
        var animation: Animation {
            .timingCurve(Double(x1), Double(y1), Double(x2), Double(y2), duration: duration)
        }
        var timingFunction: CAMediaTimingFunction {
            CAMediaTimingFunction(controlPoints: x1, y1, x2, y2)
        }
    }
    static let fast = Motion(0.1)
    static let step = Motion(0.16)
    static let flight = Motion(0.26, camera: true)
}
