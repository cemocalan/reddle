import ReddleCore
import ReddleLink
import SwiftUI
import UIKit

/// The capture and the map behind the controls, and the flight from one to the other.
@MainActor final class SceneView: UIView {
  private let stage: Stage
  let canvas: CanvasView, map: MapView
  private var flying: UIImageView?
  var viewport = CGRect.zero {
    didSet {
      guard viewport != oldValue else { return }
      (canvas.viewport, map.viewport) = (viewport, viewport)
      // The phone was turned, and there is no longer room for two.
      if stage.paired, !stage.canPair { DispatchQueue.main.async { [stage] in if !stage.canPair { stage.paired = false } } }
    }
  }
  var safe = CGRect.zero { didSet { canvas.safe = safe } }

  init(stage: Stage) {
    self.stage = stage
    (canvas, map) = (CanvasView(stage: stage), MapView(stage: stage))
    super.init(frame: .zero)
    backgroundColor = Tokens.desk.ui
    for v in [map, canvas] as [UIView] { v.autoresizingMask = [.flexibleWidth, .flexibleHeight]; addSubview(v) }
    stage.scene = self
    stage.images.onLoad = { [weak self] in self?.canvas.setNeedsLayout(); self?.map.setNeedsLayout(); self?.noteState() }
    NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.stage.images.forgetDecoded() } }
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layoutSubviews() {
    super.layoutSubviews()
    let on = stage.review.onMap
    _ = stage.shown?.id
    if flying == nil { (canvas.isHidden, map.isHidden) = (on, !on) }
    canvas.setNeedsLayout()
    map.setNeedsLayout()
    stage.prepareVideo()
    DispatchQueue.main.async { [weak self] in self?.noteState() }
  }

  /// Tells the controls whether there is something to judge.
  private func noteState() {
    let s = stage.shown.map(stage.images.state) ?? .loading
    if stage.mediaState != s { stage.mediaState = s }
  }

  func slide(forward: Bool) { canvas.slide(forward: forward) }
  func reveal(_ n: Note) { canvas.reveal(n) }
  func centre(on n: Note) { map.centre(on: n) }
  func invalidate(keys: Set<String>) {
    canvas.clearPages(for: keys)
    map.clearPages(for: keys)
    setNeedsLayout()
  }

  /// The capture shrinks into its place on the map, or grows out of it. Call before the change.
  func fly(toMap: Bool) {
    guard !UIAccessibility.isReduceMotionEnabled, window != nil, let s = stage.review.screen, let c = s.latest else { return }
    map.isHidden = false
    if toMap { map.showSelected() }
    guard let small = map.frame(of: s.id), let img = stage.images.image(c, .small) else { return }
    let big = toMap ? canvas.captureFrame : canvas.target(for: c), whole = big.intersection(viewport)
    guard !whole.isNull, whole.width > 1 else { return }
    flying?.removeFromSuperview()
    let box = UIImageView(), pic = UIImageView(image: UIImage(cgImage: img))
    box.clipsToBounds = true
    box.addSubview(pic)
    func set(_ onMap: Bool) {
      // Both ends show the same part of the capture, cut off where the end cuts it off.
      let clip = onMap ? small : whole, full = onMap ? CGRect(x: small.minX, y: small.minY, width: small.width, height: small.width / CGFloat(c.aspect)) : big
      box.frame = clip
      pic.frame = full.offsetBy(dx: -clip.minX, dy: -clip.minY)
    }
    set(!toMap)
    addSubview(box)
    flying = box
    canvas.isHidden = true
    map.alpha = toMap ? 0 : 1
    let m = Tokens.flight, a = UIViewPropertyAnimator(duration: m.duration, controlPoint1: CGPoint(x: CGFloat(m.x1), y: CGFloat(m.y1)), controlPoint2: CGPoint(x: CGFloat(m.x2), y: CGFloat(m.y2))) { set(toMap); self.map.alpha = toMap ? 1 : 0 }
    a.addCompletion { [weak self] _ in
      guard let self, flying === box else { return }
      flying = nil
      map.alpha = 1
      (canvas.isHidden, map.isHidden) = (stage.review.onMap, !stage.review.onMap)
      layoutIfNeeded()
      box.removeFromSuperview()
    }
    a.startAnimation()
  }
}

struct SceneHost: UIViewRepresentable {
  let stage: Stage
  var viewport, safe: CGRect
  func makeUIView(context: Context) -> SceneView { SceneView(stage: stage) }
  func updateUIView(_ v: SceneView, context: Context) {
    v.safe = safe
    v.viewport = viewport
    v.setNeedsLayout()
  }
}
