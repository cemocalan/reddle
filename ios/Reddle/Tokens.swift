import UIKit
import SwiftUI
import QuartzCore

/// UIKit colours resolve at draw time. Re-resolve CGColors on appearance changes.
@MainActor
enum Tokens {
    struct Swatch {
        let ui: UIColor
        var color: Color { Color(uiColor: ui) }

        init(_ light: UInt32, _ dark: UInt32? = nil, alpha: CGFloat = 1) {
            ui = UIColor { traits in
                let rgb = traits.userInterfaceStyle == .dark ? dark ?? light : light
                return UIColor(red: CGFloat(rgb >> 16) / 255,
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
    static let resolvedPin = Swatch(0x8d590a)
    static let pin = Swatch(0xcc1738)
    static let halo = Swatch(0xffffff)
    static let edge = Swatch(0x15191e, alpha: 0.53)

    enum Space {
        static let xxs: CGFloat = 4, xs: CGFloat = 8, sm: CGFloat = 12, md: CGFloat = 16
        static let lg: CGFloat = 20, xl: CGFloat = 24, xxl: CGFloat = 32, huge: CGFloat = 48
    }
    enum Radius {
        static let small: CGFloat = 5, control: CGFloat = 7, dock: CGFloat = 24, sheet: CGFloat = 20
    }
    enum Layout {
        static let bar: CGFloat = 52, rail: CGFloat = 48, dock: CGFloat = 64, hit: CGFloat = 44
        static let compactBar: CGFloat = 44, compactDock: CGFloat = 56
        static let gutter: CGFloat = 12, transport: CGFloat = 96, loupe: CGFloat = 100
    }

    /// Nominal line heights at Large. Use intrinsic scaled line heights for wrapping text.
    @MainActor
    struct Face {
        let ui: UIFont
        let lineHeight: CGFloat
        let style: UIFont.TextStyle
        var font: Font { Font(ui) }
        func scaled(for traits: UITraitCollection? = nil) -> UIFont {
            UIFontMetrics(forTextStyle: style).scaledFont(for: ui, compatibleWith: traits)
        }

        init(_ size: CGFloat, _ height: CGFloat, _ weight: UIFont.Weight,
             _ style: UIFont.TextStyle, digits: Bool = false) {
            ui = digits ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
                        : .systemFont(ofSize: size, weight: weight)
            lineHeight = height
            self.style = style
        }
    }
    static let caption = Face(13, 18, .medium, .footnote)
    static let label = Face(14, 18, .medium, .subheadline)
    static let body = Face(17, 22, .regular, .body)
    static let control = Face(16, 21, .medium, .callout)
    static let title = Face(17, 22, .semibold, .headline)
    static let heading = Face(24, 30, .semibold, .title2)
    static let counter = Face(14, 18, .medium, .subheadline, digits: true)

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
