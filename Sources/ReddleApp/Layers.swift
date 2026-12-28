import AVFoundation
import AppKit
import ReddleCore

/// A layer that draws itself once per key, so nothing is redrawn while panning.
final class DrawLayer: CALayer {
  var key = ""
  /// Dynamic colours resolve against this, not against the system setting.
  var look: NSAppearance?
  private var paint: ((CGContext, CGSize) -> Void)?

  func set(_ key: String, _ paint: @escaping (CGContext, CGSize) -> Void) {
    guard key != self.key else { return }
    self.key = key
    self.paint = paint
    setNeedsDisplay()
  }
  override func draw(in ctx: CGContext) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    // Text needs top-left coordinates whichever way the layer tree is flipped.
    if ctx.ctm.d > 0 {
      ctx.translateBy(x: 0, y: bounds.height)
      ctx.scaleBy(x: 1, y: -1)
    }
    (look ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance { paint?(ctx, bounds.size) }
    NSGraphicsContext.restoreGraphicsState()
  }
}

/// One capture on the canvas: a picture or a video, cut into slices when it is taller than a GPU texture.
final class MediaLayer: CALayer {
  let capture: Capture
  private let content = CALayer()
  private let soft = CALayer()
  private var slices: [CALayer] = []
  private var shown: CGImage?
  private(set) var video: AVPlayerLayer?
  private var waiting: NSKeyValueObservation?
  /// Called when a video's first frame arrives.
  var onReady: () -> Void = {}
  /// There is a picture to look at, not only a blank frame.
  var drawn: Bool { shown != nil || video?.isReadyForDisplay == true }

  init(_ c: Capture) {
    capture = c
    super.init()
    addSublayer(soft)
    addSublayer(content)
    content.masksToBounds = true
  }
  override init(layer: Any) {
    capture = (layer as! MediaLayer).capture
    super.init(layer: layer)
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(_ image: CGImage?, blank: CGColor) {
    if let image {
      guard image !== shown else { return }
      shown = image
      slices.forEach { $0.removeFromSuperlayer() }
      let step = 8192
      slices = stride(from: 0, to: image.height, by: step).map { y in
        let l = CALayer()
        let h = min(step, image.height - y)
        l.contents = image.height <= step ? image : image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: h))
        l.contentsGravity = .resize
        l.minificationFilter = .trilinear
        l.name = "\(CGFloat(y) / CGFloat(image.height)),\(CGFloat(h) / CGFloat(image.height))"
        content.insertSublayer(l, at: 0)
        return l
      }
      content.backgroundColor = nil
    } else if shown == nil {
      content.backgroundColor = blank
    }
  }

  func attach(_ player: AVPlayer?) {
    if video?.player === player { return }
    video?.removeFromSuperlayer()
    video = nil
    waiting = nil
    guard let player else { return }
    let v = AVPlayerLayer(player: player)
    v.videoGravity = .resize
    content.addSublayer(v)
    video = v
    waiting = v.observe(\.isReadyForDisplay) { [weak self] _, _ in
      DispatchQueue.main.async { self?.onReady() }
    }
  }

  /// `rect` is the whole capture, `clip` the part of it that may show. Both in canvas points.
  func place(_ rect: CGRect, clip: CGRect, shadow: Bool) {
    frame = clip
    content.frame = CGRect(origin: .zero, size: clip.size)
    let dx = rect.minX - clip.minX, dy = rect.minY - clip.minY
    for s in slices {
      let p = s.name!.split(separator: ",").compactMap { Double($0) }
      s.frame = CGRect(x: dx, y: dy + rect.height * p[0], width: rect.width, height: rect.height * p[1])
    }
    video?.frame = CGRect(x: dx, y: dy, width: rect.width, height: rect.height)
    let path = CGPath(rect: CGRect(origin: .zero, size: clip.size), transform: nil)
    for (l, spec) in zip([self as CALayer, soft], Tokens.mediaShadow) {
      l.shadowPath = shadow ? path : nil
      l.shadowOpacity = shadow ? Float(spec.alpha) : 0
      l.shadowRadius = spec.radius
      l.shadowOffset = CGSize(width: 0, height: spec.y)
    }
  }
}

extension Tokens.Shadow {
  var alpha: CGFloat { tint.ns.usingColorSpace(.sRGB)?.alphaComponent ?? 0 }
}

extension NSAttributedString {
  convenience init(_ s: String, _ face: Tokens.Face, _ color: NSColor, align: NSTextAlignment = .left, wrap: Bool = false, cut: NSLineBreakMode = .byTruncatingTail) {
    let p = NSMutableParagraphStyle()
    p.alignment = align
    p.lineBreakMode = wrap ? .byWordWrapping : cut
    self.init(string: s, attributes: [.font: face.ns, .foregroundColor: color, .paragraphStyle: p])
  }
}
