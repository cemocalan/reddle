import UIKit

/// One continuous stream of touches. One finger does what the subclass says, two fingers always move and zoom, and a second finger takes back whatever the first one started.
@MainActor class TouchSurface: UIView {
  private enum Phase { case idle, undecided, one, two, over }
  private var phase = Phase.idle
  private var fingers: [UITouch] = []
  private(set) var start = CGPoint.zero
  private var last: (mid: CGPoint, span: CGFloat) = (.zero, 1)
  private var trail: [(at: TimeInterval, p: CGPoint)] = []
  private var lastTap: (at: TimeInterval, p: CGPoint)?
  private var link: CADisplayLink?
  private var step: ((CFTimeInterval) -> Bool)?
  private var stepped: CFTimeInterval = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    isMultipleTouchEnabled = true
  }
  required init?(coder: NSCoder) { fatalError() }
  /// Nothing inside takes a touch. A view in there would only get the first finger.
  override func hitTest(_ p: CGPoint, with event: UIEvent?) -> UIView? { super.hitTest(p, with: event) == nil ? nil : self }

  // MARK: for the subclass

  /// Drawing starts at once. Everything else waits until the finger has moved.
  var startsAtOnce: Bool { false }
  func touched() {}
  func began(at p: CGPoint, toward d: CGPoint) {}
  func moved(to p: CGPoint, touch: UITouch, event: UIEvent?) {}
  func ended(at p: CGPoint, speed: CGPoint) {}
  func cancelled() {}
  func tapped(at p: CGPoint) {}
  /// True when a second tap may follow and mean something else.
  func doubleTapped(at p: CGPoint) {}
  func zoomed(by k: CGFloat, from a: CGPoint, to b: CGPoint) {}
  func zoomEnded() {}

  var isTouched: Bool { phase != .idle }
  func cancelTouches() {
    if phase == .one { cancelled() }
    if !fingers.isEmpty { phase = .over }
  }

  // MARK: touches

  private var mid: CGPoint { CGPoint(x: fingers.map { $0.location(in: self).x }.reduce(0, +) / CGFloat(fingers.count), y: fingers.map { $0.location(in: self).y }.reduce(0, +) / CGFloat(fingers.count)) }
  private var span: CGFloat {
    guard fingers.count > 1 else { return 1 }
    let m = mid
    return max(1, fingers.map { let p = $0.location(in: self); return hypot(p.x - m.x, p.y - m.y) }.reduce(0, +) / CGFloat(fingers.count) * 2)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    stopMotion()
    fingers += touches.filter { !fingers.contains($0) }
    if fingers.count == 1, phase == .idle, let t = fingers.first {
      start = t.location(in: self)
      trail = [(t.timestamp, start)]
      touched()
      if startsAtOnce { phase = .one; began(at: start, toward: .zero) } else { phase = .undecided }
    } else if fingers.count > 1, phase != .over {
      if phase == .one { cancelled() }
      lastTap = nil
      phase = .two
      last = (mid, span)
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    switch phase {
    case .undecided, .one:
      guard let t = fingers.first, touches.contains(t) else { return }
      let p = t.location(in: self)
      trail.append((t.timestamp, p))
      if trail.count > 12 { trail.removeFirst() }
      if phase == .undecided {
        let d = CGPoint(x: p.x - start.x, y: p.y - start.y)
        guard hypot(d.x, d.y) > 8 else { return }
        phase = .one
        began(at: start, toward: d)
      }
      moved(to: p, touch: t, event: event)
    case .two:
      let now = (mid: mid, span: span)
      zoomed(by: now.span / last.span, from: last.mid, to: now.mid)
      last = now
    case .idle, .over: break
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    let p = touches.first?.location(in: self) ?? .zero, at = touches.first?.timestamp ?? 0
    fingers.removeAll { touches.contains($0) }
    switch phase {
    case .undecided:
      if let l = lastTap, at - l.at < 0.28, hypot(l.p.x - p.x, l.p.y - p.y) < 28 {
        lastTap = nil
        doubleTapped(at: p)
      } else {
        lastTap = (at, p)
        tapped(at: p)
      }
    case .one: ended(at: p, speed: speed(at))
    case .two: phase = .over; zoomEnded()
    case .idle, .over: break
    }
    if fingers.isEmpty { phase = .idle }
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    fingers.removeAll { touches.contains($0) }
    if phase == .one { cancelled() }
    if phase == .two { zoomEnded() }
    phase = fingers.isEmpty ? .idle : .over
  }

  /// Points per second over the last tenth of a second.
  private func speed(_ now: TimeInterval) -> CGPoint {
    let t = trail.filter { now - $0.at < 0.1 }
    guard let a = t.first, let b = t.last, b.at - a.at > 0.01 else { return .zero }
    return CGPoint(x: (b.p.x - a.p.x) / (b.at - a.at), y: (b.p.y - a.p.y) / (b.at - a.at))
  }

  // MARK: motion

  /// Runs once per frame until it returns false.
  func run(_ body: @escaping (CFTimeInterval) -> Bool) {
    step = body
    stepped = CACurrentMediaTime()
    guard link == nil else { return }
    let l = CADisplayLink(target: self, selector: #selector(tick))
    l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    l.add(to: .main, forMode: .common)
    link = l
  }
  @objc private func tick() {
    let now = CACurrentMediaTime(), dt = min(0.05, now - stepped)
    stepped = now
    if step?(dt) != true { stopMotion() }
  }
  func stopMotion() {
    link?.invalidate()
    link = nil
    step = nil
  }
  /// Goes on after the finger lifted and slows down like any scroll view. `by` returns false at the end of the road.
  func coast(_ speed: CGPoint, by: @escaping (CGPoint) -> Bool) {
    guard !UIAccessibility.isReduceMotionEnabled, hypot(speed.x, speed.y) > 60 else { return }
    var v = speed
    run { dt in
      let k = pow(0.998, dt * 1000)
      v = CGPoint(x: v.x * k, y: v.y * k)
      return by(CGPoint(x: v.x * dt, y: v.y * dt)) && hypot(v.x, v.y) > 12
    }
  }
  /// Goes from 0 to 1 along the curve of `m`.
  func ease(_ m: Tokens.Motion, _ body: @escaping (CGFloat) -> Void, end: @escaping () -> Void = {}) {
    guard !UIAccessibility.isReduceMotionEnabled else { body(1); end(); return }
    var t = 0.0
    run { dt in
      t = min(1, t + dt / m.duration)
      body(m.at(t))
      if t >= 1 { DispatchQueue.main.async { end() } }
      return t < 1
    }
  }
}

extension Tokens.Motion {
  /// The curve as a number, for what is not a layer animation.
  func at(_ x: Double) -> CGFloat {
    func b(_ t: Double, _ a: Double, _ c: Double) -> Double { 3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * c + t * t * t }
    var lo = 0.0, hi = 1.0
    for _ in 0..<16 { let m = (lo + hi) / 2; if b(m, Double(x1), Double(x2)) < x { lo = m } else { hi = m } }
    return CGFloat(b((lo + hi) / 2, Double(y1), Double(y2)))
  }
}

extension CGPoint {
  func distance(_ o: CGPoint) -> CGFloat { hypot(x - o.x, y - o.y) }
}
/// Changes layers without the system's own quarter second of animation.
@MainActor func atOnce(_ body: () -> Void) {
  CATransaction.begin()
  CATransaction.setDisableActions(true)
  body()
  CATransaction.commit()
}
