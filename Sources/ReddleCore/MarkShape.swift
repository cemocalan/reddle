import CoreGraphics
import Foundation

/// Marks at constant size on screen, whatever the zoom.
public enum MarkShape {
  public static func stroke(_ m: Mark, in r: CGRect) -> CGPath {
    func p(_ q: Pt) -> CGPoint { CGPoint(x: r.minX + q.x * r.width, y: r.minY + q.y * r.height) }
    func f(_ q: URect) -> CGRect { CGRect(x: r.minX + q.x * r.width, y: r.minY + q.y * r.height, width: q.w * r.width, height: q.h * r.height) }
    let path = CGMutablePath()
    switch m {
    case .point(let c): path.addEllipse(in: CGRect(x: p(c).x - 1, y: p(c).y - 1, width: 2, height: 2))
    case .box(let q):
      let b = f(q), k = min(3, b.width / 2, b.height / 2)
      path.addRoundedRect(in: b, cornerWidth: k, cornerHeight: k)
    case .ellipse(let q): path.addEllipse(in: f(q))
    case .arrow(let a, let b):
      let a = p(a), b = p(b), d = hypot(b.x - a.x, b.y - a.y), head = min(12, d / 2), t = atan2(b.y - a.y, b.x - a.x)
      path.move(to: a)
      path.addLine(to: b)
      path.move(to: CGPoint(x: b.x - cos(t - .pi / 6) * head, y: b.y - sin(t - .pi / 6) * head))
      path.addLine(to: b)
      path.addLine(to: CGPoint(x: b.x - cos(t + .pi / 6) * head, y: b.y - sin(t + .pi / 6) * head))
    case .pen(let pts):
      let q = pts.map(p)
      guard let first = q.first else { break }
      path.move(to: first)
      if q.count < 3 { q.dropFirst().forEach { path.addLine(to: $0) } } else {
        for i in 1..<(q.count - 1) { path.addQuadCurve(to: CGPoint(x: (q[i].x + q[i + 1].x) / 2, y: (q[i].y + q[i + 1].y) / 2), control: q[i]) }
        path.addLine(to: q.last!)
      }
    }
    return path
  }

  /// Where the numbered pin goes: clear of what the mark points at.
  public static func pin(_ m: Mark, in r: CGRect) -> CGPoint {
    func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
    switch m {
    case .point(let c): return CGPoint(x: p(c.x, c.y).x + 13, y: p(c.x, c.y).y - 13)
    case .box(let b): return p(b.maxX, b.y)
    case .ellipse(let b):
      let q = p(b.midX, b.midY)
      return CGPoint(x: q.x + b.w * r.width / 2 * 0.76 + 5, y: q.y - b.h * r.height / 2 * 0.76 - 5)
    case .arrow(let a, _): return p(a.x, a.y)
    case .pen(let pts): return pts.last.map { p($0.x, $0.y) } ?? .zero
    }
  }
}
