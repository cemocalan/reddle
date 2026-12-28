#if os(macOS)  // only the Mac makes the files an agent reads
import AppKit
import CoreGraphics

/// Draws review marks onto an image so an agent can see what the reviewer pointed at.
public enum MarkRenderer {
  static let ink = CGColor(srgbRed: 0.93, green: 0.13, blue: 0.16, alpha: 1)
  static let halo = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

  public struct Group {
    public var label: String
    public var marks: [Mark]
    public init(label: String, marks: [Mark]) { (self.label, self.marks) = (label, marks) }
  }

  /// Path in top-left coordinates for a capture drawn at `size`.
  public static func path(_ mark: Mark, size: CGSize, unit: CGFloat) -> CGPath {
    func p(_ q: Pt) -> CGPoint { CGPoint(x: q.x * size.width, y: q.y * size.height) }
    func r(_ q: URect) -> CGRect { CGRect(x: q.x * size.width, y: q.y * size.height, width: q.w * size.width, height: q.h * size.height) }
    let path = CGMutablePath()
    switch mark {
    case .point(let c):
      let c = p(c)
      path.addEllipse(in: CGRect(x: c.x - 9 * unit, y: c.y - 9 * unit, width: 18 * unit, height: 18 * unit))
    case .box(let q):
      let q = r(q), k = min(4 * unit, q.width / 2, q.height / 2)
      path.addRoundedRect(in: q, cornerWidth: k, cornerHeight: k)
    case .ellipse(let q): path.addEllipse(in: r(q))
    case .arrow(let a, let b):
      let a = p(a), b = p(b)
      path.move(to: a)
      path.addLine(to: b)
      let angle = atan2(b.y - a.y, b.x - a.x)
      let head = min(14 * unit, hypot(b.x - a.x, b.y - a.y) * 0.6)
      for side in [-0.5, 0.5] {
        path.move(to: b)
        path.addLine(to: CGPoint(x: b.x - cos(angle + side) * head, y: b.y - sin(angle + side) * head))
      }
    case .pen(let pts):
      let pts = pts.map(p)
      guard let first = pts.first else { break }
      path.move(to: first)
      if pts.count < 3 { pts.dropFirst().forEach { path.addLine(to: $0) } } else {
        for i in 1..<(pts.count - 1) {
          path.addQuadCurve(to: CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2), control: pts[i])
        }
        path.addLine(to: pts.last!)
      }
    }
    return path
  }

  static func draw(_ groups: [Group], in ctx: CGContext, size: CGSize, visible: CGRect, unit: CGFloat) {
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    for g in groups {
      for m in g.marks {
        let shape = path(m, size: size, unit: unit)
        for (color, width) in [(halo, 5.5), (ink, 3.0)] {
          ctx.addPath(shape)
          ctx.setStrokeColor(color)
          ctx.setLineWidth(width * unit)
          ctx.strokePath()
        }
      }
    }
    for g in groups where !g.label.isEmpty {
      guard let m = g.marks.first else { continue }
      let b = path(m, size: size, unit: unit).boundingBox
      let text = NSAttributedString(
        string: g.label, attributes: [.font: NSFont.systemFont(ofSize: 13 * unit, weight: .bold), .foregroundColor: NSColor.white])
      let t = text.size()
      let h = 20 * unit, w = max(t.width + 12 * unit, h), gap = 4 * unit
      var box = CGRect(x: b.minX - w / 2, y: b.minY - h - gap, width: w, height: h)
      if box.minY < visible.minY + gap { box.origin.y = b.maxY + gap }
      box.origin.x = min(max(box.minX, visible.minX + gap), visible.maxX - w - gap)
      box.origin.y = min(max(box.minY, visible.minY + gap), visible.maxY - h - gap)
      let tag = CGPath(roundedRect: box, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)
      ctx.addPath(tag)
      ctx.setFillColor(ink)
      ctx.fillPath()
      ctx.addPath(tag)
      ctx.setStrokeColor(halo)
      ctx.setLineWidth(1.5 * unit)
      ctx.strokePath()
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
      text.draw(at: CGPoint(x: box.midX - t.width / 2, y: box.midY - t.height / 2))
      NSGraphicsContext.restoreGraphicsState()
    }
  }

  static func compose(_ image: CGImage, crop: CGRect, out: CGSize, groups: [Group]) -> CGImage? {
    guard let part = image.cropping(to: crop),
      let ctx = CGContext(
        data: nil, width: Int(out.width), height: Int(out.height), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.interpolationQuality = .high
    ctx.setFillColor(halo)
    ctx.fill(CGRect(origin: .zero, size: out))
    ctx.draw(part, in: CGRect(origin: .zero, size: out))
    ctx.translateBy(x: 0, y: out.height)
    ctx.scaleBy(x: 1, y: -1)
    let k = out.width / crop.width
    ctx.translateBy(x: -crop.minX * k, y: -crop.minY * k)
    draw(
      groups, in: ctx, size: CGSize(width: CGFloat(image.width) * k, height: CGFloat(image.height) * k),
      visible: CGRect(x: crop.minX * k, y: crop.minY * k, width: out.width, height: out.height),
      unit: max(1, min(out.width, out.height) / 520))
    return ctx.makeImage()
  }

  /// The whole capture with marks. The long edge is capped, but a tall page keeps a readable width.
  public static func full(_ image: CGImage, _ groups: [Group]) -> CGImage? {
    let w = CGFloat(image.width), h = CGFloat(image.height)
    let k = min(1, max(2000 / max(w, h), min(1, 700 / w)))
    return compose(image, crop: CGRect(x: 0, y: 0, width: w, height: h), out: CGSize(width: (w * k).rounded(), height: (h * k).rounded()), groups: groups)
  }

  /// Frames of a video in reading order, each with its time below. `key` is the one the note is about.
  public static func sheet(_ frames: [(time: Double, image: CGImage)], key: Double? = nil) -> CGImage? {
    guard frames.count > 1, let first = frames.first?.image else { return nil }
    let ratio = CGFloat(first.width) / CGFloat(first.height), columns = min(frames.count, ratio < 0.8 ? 6 : 4), gap: CGFloat = 8, line: CGFloat = 26
    let tile = min(CGFloat(first.width), (1600 - gap * CGFloat(columns + 1)) / CGFloat(columns)).rounded(.down), high = (tile / ratio).rounded()
    let rows = (frames.count + columns - 1) / columns
    let size = CGSize(width: gap + CGFloat(columns) * (tile + gap), height: gap + CGFloat(rows) * (high + line + gap))
    guard
      let ctx = CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.interpolationQuality = .high
    ctx.setFillColor(halo)
    ctx.fill(CGRect(origin: .zero, size: size))
    let near = key.flatMap { k in frames.indices.min { abs(frames[$0].time - k) < abs(frames[$1].time - k) } }
    let times = Store.timecodes(frames.map(\.time))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    for (i, f) in frames.enumerated() {
      let x = gap + CGFloat(i % columns) * (tile + gap), top = gap + CGFloat(i / columns) * (high + line + gap)
      let r = CGRect(x: x, y: size.height - top - high, width: tile, height: high)
      ctx.draw(f.image, in: r)
      if i == near {
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(4)
        ctx.stroke(r.insetBy(dx: -2, dy: -2))
      }
      NSAttributedString(
        string: times[i], attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold), .foregroundColor: NSColor(cgColor: i == near ? ink : .black)!]
      ).draw(at: CGPoint(x: x, y: r.minY - line + 3))
    }
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()
  }

  /// A close-up around the marks, or nil when it would show nearly the whole capture anyway.
  public static func detail(_ image: CGImage, _ groups: [Group]) -> CGImage? {
    let w = CGFloat(image.width), h = CGFloat(image.height)
    let bounds = groups.flatMap(\.marks).map(\.bounds)
    guard let first = bounds.first else { return nil }
    let u = bounds.dropFirst().reduce(first) { $0.union($1) }
    let target = CGRect(x: u.x * w, y: u.y * h, width: u.w * w, height: u.h * h)
    let side = min(w, h), pad = side * 0.12
    let crop = target.insetBy(dx: -max(pad, (side * 0.55 - target.width) / 2), dy: -max(pad, (side * 0.55 - target.height) / 2))
      .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
    if crop.isEmpty || crop.width * crop.height > w * h * 0.7 { return nil }
    let z = min(2, max(1, 900 / max(crop.width, crop.height)), 1600 / max(crop.width, crop.height))
    return compose(image, crop: crop, out: CGSize(width: (crop.width * z).rounded(), height: (crop.height * z).rounded()), groups: groups)
  }
}
#endif
