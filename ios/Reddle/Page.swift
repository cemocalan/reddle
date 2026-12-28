import AVFoundation
import ReddleCore
import UIKit

/// One capture on the canvas: a picture or a video, cut into slices when it is taller than a texture.
@MainActor final class Page: UIView {
  let capture: Capture
  private let content = CALayer()
  private let soft = CALayer()
  private var slices: [(layer: CALayer, top: CGFloat, height: CGFloat)] = []
  private(set) var image: CGImage?
  private(set) var video: AVPlayerLayer?
  private var ready: NSKeyValueObservation?
  private(set) var rect = CGRect.zero

  init(_ c: Capture) {
    capture = c
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    layer.addSublayer(soft)
    layer.addSublayer(content)
    content.masksToBounds = true
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(_ new: CGImage?) {
    guard let new else {
      if image == nil { content.backgroundColor = Tokens.inset.ui.cgColor }
      return
    }
    guard new !== image else { return }
    image = new
    slices.forEach { $0.layer.removeFromSuperlayer() }
    let step = 8192, h = new.height
    slices = stride(from: 0, to: h, by: step).map { y in
      let l = CALayer(), part = min(step, h - y)
      l.contents = h <= step ? new : new.cropping(to: CGRect(x: 0, y: y, width: new.width, height: part))
      l.contentsGravity = .resize
      l.minificationFilter = .trilinear
      content.insertSublayer(l, at: 0)
      return (l, CGFloat(y) / CGFloat(h), CGFloat(part) / CGFloat(h))
    }
    content.backgroundColor = nil
  }

  /// Drops any displayed image layers so a removed capture does not remain painted behind the placeholder.
  func clear() {
    image = nil
    slices.forEach { $0.layer.removeFromSuperlayer() }
    slices = []
    content.backgroundColor = Tokens.inset.ui.cgColor
  }

  func attach(_ player: AVPlayer?, onReady: @escaping () -> Void = {}) {
    guard video?.player !== player else { return }
    video?.removeFromSuperlayer()
    (video, ready) = (nil, nil)
    guard let player else { return }
    let v = AVPlayerLayer(player: player)
    v.videoGravity = .resize
    v.isHidden = !v.isReadyForDisplay  // the still stays until there is a frame
    content.addSublayer(v)
    video = v
    ready = v.observe(\.isReadyForDisplay) { l, _ in
      DispatchQueue.main.async { l.isHidden = !l.isReadyForDisplay; onReady() }
    }
  }

  /// `rect` is the whole capture, `clip` the part of it that may show.
  func place(_ rect: CGRect, clip: CGRect, shadow: Bool) {
    self.rect = rect
    let seen = rect.intersection(clip)
    let box = seen.isNull ? CGRect(origin: rect.origin, size: .zero) : seen
    frame = box
    content.frame = CGRect(origin: .zero, size: box.size)
    let dx = rect.minX - box.minX, dy = rect.minY - box.minY
    for s in slices { s.layer.frame = CGRect(x: dx, y: dy + rect.height * s.top, width: rect.width, height: rect.height * s.height) }
    video?.frame = CGRect(x: dx, y: dy, width: rect.width, height: rect.height)
    let path = CGPath(rect: CGRect(origin: .zero, size: box.size), transform: nil)
    for (l, spec) in zip([layer, soft], Tokens.mediaShadow) {
      l.shadowPath = shadow ? path : nil
      l.shadowColor = spec.tint.ui.withAlphaComponent(1).cgColor
      l.shadowOpacity = shadow ? Float(spec.tint.ui.cgColor.alpha) : 0
      l.shadowRadius = spec.radius
      l.shadowOffset = CGSize(width: 0, height: spec.y)
    }
  }
}

/// A round window that shows what is under the finger, larger.
@MainActor final class Loupe: UIView {
  private let clip = UIView(), picture = CALayer(), cross = CAShapeLayer(), crossHalo = CAShapeLayer()
  private let inks = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()]
  private static let size = Tokens.Layout.loupe, zoom: CGFloat = 2.5
  /// Above, below, left or right of the finger. Stays where it is until the finger would touch it.
  private var place: Int?

  init() {
    super.init(frame: CGRect(x: 0, y: 0, width: Loupe.size, height: Loupe.size))
    isUserInteractionEnabled = false
    isHidden = true
    let r = Loupe.size / 2, spec = Tokens.sheetShadow[1]
    layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
    (layer.shadowColor, layer.shadowOpacity, layer.shadowRadius, layer.shadowOffset) = (UIColor.black.cgColor, 0.22, spec.radius / 2, CGSize(width: 0, height: 5))
    clip.frame = bounds
    clip.layer.cornerRadius = r
    clip.clipsToBounds = true
    clip.layer.borderWidth = 1
    clip.layer.borderColor = UIColor.white.cgColor
    addSubview(clip)
    clip.layer.addSublayer(picture)
    picture.magnificationFilter = .nearest
    for (l, (w, c)) in zip(inks, [(9.0, Tokens.edge), (7.0, Tokens.halo), (4.0, Tokens.mark)] as [(CGFloat, Tokens.Swatch)]) {
      l.lineWidth = w
      l.strokeColor = c.ui.cgColor
      l.fillColor = nil
      (l.lineCap, l.lineJoin) = (.round, .round)
      clip.layer.addSublayer(l)
    }
    let p = CGMutablePath()
    for (x, y) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1)] as [(CGFloat, CGFloat)] {
      p.move(to: CGPoint(x: r + x * 4, y: r + y * 4))
      p.addLine(to: CGPoint(x: r + x * 12, y: r + y * 12))
    }
    for (l, w, c) in [(crossHalo, 3.0, UIColor.white), (cross, 1.0, UIColor(red: 0.14, green: 0.15, blue: 0.17, alpha: 1))] as [(CAShapeLayer, CGFloat, UIColor)] {
      (l.path, l.lineWidth, l.strokeColor, l.fillColor) = (p, w, c.cgColor, nil)
      clip.layer.addSublayer(l)
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  /// `point` is where the mark goes, which is not the finger in fine mode.
  func show(finger: CGPoint, point: CGPoint, rect: CGRect, image: CGImage?, path: (CGRect) -> CGPath?, room: CGRect) {
    let r = Loupe.size / 2, area = room.insetBy(dx: 8 + r, dy: 8 + r)
    func spot(_ i: Int) -> CGPoint {
      let d = [CGPoint(x: 0, y: -90), CGPoint(x: 0, y: 110), CGPoint(x: -110, y: 0), CGPoint(x: 110, y: 0)][i]
      return CGPoint(x: min(max(finger.x + d.x, area.minX), area.maxX), y: min(max(finger.y + d.y, area.minY), area.maxY))
    }
    func clear(_ i: Int) -> Bool { spot(i).distance(finger) >= 72 }
    if place.map({ !clear($0) }) ?? true { place = [0, 1, finger.x > room.midX ? 2 : 3, finger.x > room.midX ? 3 : 2].first(where: clear) ?? 0 }
    atOnce {
      isHidden = false
      center = spot(place!)
      let k = Loupe.zoom, big = CGRect(x: r - (point.x - rect.minX) * k, y: r - (point.y - rect.minY) * k, width: rect.width * k, height: rect.height * k)
      picture.contents = image
      picture.frame = big
      clip.backgroundColor = Tokens.desk.ui
      let p = path(big)
      inks.forEach { $0.path = p }
    }
  }
  func hide() { isHidden = true; place = nil }
}

/// The number that leads to a note.
@MainActor final class Pin: UIView {
  let id: String
  /// The notes behind a count, when this is one.
  var more: [String] = []
  private(set) var text = ""
  private var fill = UIColor.clear, chosen = false
  var open: () -> Void = {}

  init(_ id: String) {
    self.id = id
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    isOpaque = false
    contentMode = .redraw
  }
  required init?(coder: NSCoder) { fatalError() }

  static func size(_ text: String) -> CGSize { CGSize(width: max(23, 13 + CGFloat(text.count) * 7), height: 23) }

  func set(_ text: String, fill: UIColor, chosen: Bool) {
    guard text != self.text || fill != self.fill || chosen != self.chosen else { return }
    (self.text, self.fill, self.chosen) = (text, fill, chosen)
    setNeedsDisplay()
  }
  override func draw(_ all: CGRect) {
    func pill(_ r: CGRect, _ c: UIColor) { c.setFill(); UIBezierPath(roundedRect: r, cornerRadius: r.height / 2).fill() }
    let b = bounds.insetBy(dx: 3, dy: 3), count = !more.isEmpty
    pill(b.insetBy(dx: chosen ? -2.5 : -1, dy: chosen ? -2.5 : -1), UIColor(red: 0.08, green: 0.1, blue: 0.12, alpha: chosen ? 0.85 : 0.53))
    pill(b, .white)
    if !count { pill(b.insetBy(dx: 2, dy: 2), fill) }
    let ink = count ? UIColor(red: 0.137, green: 0.149, blue: 0.169, alpha: 1) : .white
    if text.isEmpty {
      // Made here and not on the Mac yet, so it has no number.
      let i = UIImage(systemName: "clock", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))!.withTintColor(ink, renderingMode: .alwaysOriginal)
      i.draw(at: CGPoint(x: b.midX - i.size.width / 2, y: b.midY - i.size.height / 2))
    } else {
      let s = NSAttributedString(string: text, attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: ink]), t = s.size()
      s.draw(at: CGPoint(x: b.midX - t.width / 2, y: b.midY - t.height / 2))
    }
  }
  override func accessibilityActivate() -> Bool { open(); return true }
}
