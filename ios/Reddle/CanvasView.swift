import AVFoundation
import ReddleCore
import ReddleLink
import UIKit

/// The capture on show, with its marks. Everything on it happens through touches in one place.
@MainActor final class CanvasView: TouchSurface {
  /// How a capture is looked at. `x` and `y` are the middle of the view, in fractions of the capture.
  struct Look: Equatable {
    enum Mode { case fit, width, free }
    var mode = Mode.fit
    /// Times the size that fits.
    var scale: CGFloat = 1
    var x: CGFloat = 0.5, y: CGFloat = 0.5
  }

  private unowned let stage: Stage
  private var pages: [String: Page] = [:]
  private var looks: [String: Look] = [:]
  /// While a note is written or read on half a sheet, its mark is kept in view. Afterwards the old look comes back.
  private var closeUp: (key: String, look: Look)?
  private var placed: [(capture: Capture, rect: CGRect)] = []
  private var showing = ""
  private var arriving: Bool?
  private var blend: (from: CGRect, t: CGFloat)?
  private var shift: CGFloat = 0
  private let media = UIView(), ink = CALayer(), pinBox = UIView(), loupe = Loupe(), bar = CALayer(), divider = CALayer()
  private let inks = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()], leads = [CAShapeLayer(), CAShapeLayer()], hot = CAShapeLayer()
  private let captions = [UILabel(), UILabel()], hint = UILabel()
  private var hintTimer: Timer?
  private var pins: [String: Pin] = [:]
  /// Which corner of its mark each number sits at, so it stays there while the reviewer zooms.
  private var corner: [String: Int] = [:]
  private var hits: [(pin: Pin, rect: CGRect)] = []
  private let light = UIImpactFeedbackGenerator(style: .light), tick = UISelectionFeedbackGenerator()
  private var barTimer: Timer?

  /// Where captures go. Everything around it belongs to the controls.
  var viewport = CGRect.zero { didSet { if viewport != oldValue { viewportChanged(oldValue) } } }
  /// What the loupe must stay inside of.
  var safe = CGRect.zero

  init(stage: Stage) {
    self.stage = stage
    super.init(frame: .zero)
    addSubview(media)
    layer.addSublayer(ink)
    for (l, (w, c)) in zip(inks, [(7.0, Tokens.edge), (5.0, Tokens.halo), (2.5, Tokens.mark)] as [(CGFloat, Tokens.Swatch)]) { style(l, w, c.ui) }
    for (l, (w, c)) in zip(leads, [(3.0, Tokens.halo), (1.0, Tokens.ink)] as [(CGFloat, Tokens.Swatch)]) { style(l, w, c.ui) }
    style(hot, 1.5, Tokens.ink.ui)
    hot.lineDashPattern = [5, 4]
    bar.backgroundColor = Tokens.muted.ui.cgColor
    bar.cornerRadius = 1.5
    bar.opacity = 0
    layer.addSublayer(bar)
    for (l, t) in zip(captions + [hint], ["Before", "After", "Double-tap to zoom"]) {
      (l.text, l.textAlignment, l.textColor, l.isHidden) = (t, .center, Tokens.subtle.ui, true)
      (l.font, l.adjustsFontForContentSizeCategory, l.adjustsFontSizeToFitWidth, l.isAccessibilityElement) = (Tokens.label.scaled(), true, true, false)
      addSubview(l)
    }
    pinBox.isUserInteractionEnabled = false
    addSubview(pinBox)
    addSubview(loupe)
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: CanvasView, _) in v.recolour() }
  }
  required init?(coder: NSCoder) { fatalError() }

  private func style(_ l: CAShapeLayer, _ w: CGFloat, _ c: UIColor) {
    (l.lineWidth, l.strokeColor, l.fillColor, l.lineCap, l.lineJoin) = (w, c.cgColor, nil, .round, .round)
    ink.addSublayer(l)
  }
  private func recolour() {
    leads[1].strokeColor = Tokens.ink.ui.resolvedColor(with: traitCollection).cgColor
    hot.strokeColor = Tokens.ink.ui.resolvedColor(with: traitCollection).cgColor
    bar.backgroundColor = Tokens.muted.ui.resolvedColor(with: traitCollection).cgColor
    setNeedsLayout()
  }

  // MARK: geometry

  private var key: String { stage.pair.map { "\($0.before.id)+\($0.after.id)" } ?? stage.shown?.id ?? "" }

  private func fit(_ c: Capture, _ v: CGRect) -> CGFloat { min(v.width / CGFloat(max(1, c.width)), v.height / CGFloat(max(1, c.height))) }
  private func isLong(_ c: Capture, _ v: CGRect) -> Bool { MapLayout.isLong(c) && v.width / CGFloat(c.aspect) > 1.5 * v.height }
  private func opening(_ c: Capture) -> Look { isLong(c, viewport) ? Look(mode: .width, y: 0) : Look() }

  private func size(_ c: Capture, _ l: Look, _ v: CGRect) -> CGSize {
    let f = fit(c, v), s = switch l.mode { case .fit: f; case .width: v.width / CGFloat(max(1, c.width)); case .free: min(max(f, f * l.scale), max(8, f)) }
    return CGSize(width: CGFloat(c.width) * s, height: CGFloat(c.height) * s)
  }
  private func middle(_ at: CGFloat, _ size: CGFloat, _ room: CGFloat) -> CGFloat {
    let half = room / 2 / max(1, size)
    return size <= room ? 0.5 : min(max(at, half), 1 - half)
  }
  private func rect(_ c: Capture, _ l: Look, _ v: CGRect) -> CGRect {
    let z = size(c, l, v)
    return CGRect(x: v.midX - middle(l.x, z.width, v.width) * z.width, y: v.midY - middle(l.y, z.height, v.height) * z.height, width: z.width, height: z.height)
  }
  /// The look that puts a capture where it is right now.
  private func look(at r: CGRect, _ c: Capture, _ v: CGRect) -> Look {
    let f = fit(c, v), s = r.width / CGFloat(max(1, c.width))
    var l = Look(mode: s <= f * 1.002 ? .fit : .free, scale: s / f, x: (v.midX - r.minX) / max(1, r.width), y: (v.midY - r.minY) / max(1, r.height))
    (l.x, l.y) = (middle(l.x, r.width, v.width), middle(l.y, r.height, v.height))
    return l
  }

  private var look: Look {
    get {
      guard let c = stage.shown else { return Look() }
      if let u = closeUp { return u.look }
      if let l = looks[key] { return l }
      if let m = stage.review.camera, !stage.fixing, stage.pair == nil { return Look(mode: .free, scale: m.scale, x: m.x, y: m.y) }
      return opening(c)
    }
    set {
      if closeUp != nil { closeUp!.look = newValue; return }
      looks[key] = newValue
      if stage.pair == nil, !stage.fixing, let c = stage.shown {
        let z = size(c, newValue, viewport).width / (fit(c, viewport) * CGFloat(max(1, c.width)))
        stage.review.camera = newValue.mode == .fit ? nil : Review.Camera(scale: z, x: newValue.x, y: newValue.y)
      }
    }
  }
  private var shownRect: CGRect { placed.first?.rect ?? .zero }

  private func viewportChanged(_ old: CGRect) {
    guard old != .zero, !placed.isEmpty else { return setNeedsLayout() }
    cancelTouches()
    glide()
  }

  /// Moves from where the capture is now to where it belongs.
  private func glide() {
    guard let from = placed.first?.rect, window != nil else { return setNeedsLayout() }
    blend = (from, 0)
    ease(Tokens.step) { [weak self] t in self?.blend?.t = t; self?.setNeedsLayout() } end: { [weak self] in self?.blend = nil; self?.setNeedsLayout() }
  }
  /// A finger came down in the middle of a movement. Everything goes on from what is on screen.
  private func freeze() {
    if let c = stage.shown, blend != nil {
      let r = shownRect
      blend = nil
      look = look(at: r, c, viewport)
    }
  }

  // MARK: commands

  func fitWhole() { glide(); look = Look(); setNeedsLayout() }
  func fitWidth() {
    guard stage.shown != nil else { return }
    let was = look
    glide()
    look = Look(mode: .width, y: was.mode == .fit ? 0 : was.y)
  }
  func actualSize() {
    guard let c = stage.shown else { return }
    let was = look
    glide()
    look = Look(mode: .free, scale: 1 / fit(c, viewport), x: was.x, y: was.y)
  }
  func zoom(by k: CGFloat, at p: CGPoint? = nil) {
    guard let c = stage.shown else { return }
    let r = shownRect, at = p ?? CGPoint(x: viewport.midX, y: viewport.midY)
    let to = scaled(r, by: k, from: at, to: at, c)
    glide()
    look = look(at: to, c, viewport)
  }
  private func scaled(_ r: CGRect, by k: CGFloat, from a: CGPoint, to b: CGPoint, _ c: Capture) -> CGRect {
    let f = fit(c, viewport), w = min(max(r.width * k, f * CGFloat(c.width)), max(8, f) * CGFloat(c.width)), z = w / max(1, r.width)
    return CGRect(x: b.x - (a.x - r.minX) * z, y: b.y - (a.y - r.minY) * z, width: w, height: r.height * z)
  }
  /// Brings the marks of a note into view on a long page. Everything else shows whole.
  func reveal(_ n: Note) {
    guard let c = stage.shown else { return }
    if isLong(c, viewport), let b = bounds(of: n.marks) { looks[key] = Look(mode: .width, y: b.midY) } else { looks[key] = nil; stage.review.camera = nil }
    setNeedsLayout()
  }
  private func bounds(of marks: [Mark]) -> CGRect? {
    marks.last.map { let b = $0.bounds; return CGRect(x: b.x, y: b.y, width: b.w, height: b.h) }
  }

  /// The next change of capture comes in from the right, or from the left.
  func slide(forward: Bool) { arriving = forward }

  // MARK: layout

  /// UIKit notices everything that is read in here and calls it again when any of it changes.
  override func layoutSubviews() {
    super.layoutSubviews()
    media.frame = bounds
    pinBox.frame = bounds
    atOnce { layoutScene() }
  }

  private func layoutScene() {
    guard viewport.width > 40, viewport.height > 40, let c = stage.shown else {
      pages.values.forEach { $0.removeFromSuperview() }
      (pages, placed, showing) = ([:], [], "")
      layoutMarks()
      return
    }
    _ = stage.playback.time
    let pair = stage.pair, both = stage.paired && stage.canPair, k = key
    if k != showing { cameTo(k) }
    updateCloseUp(c)

    var keep: Set<String> = []
    placed = []
    if both, let pair {
      let w = (viewport.width - 12) / 2
      for (i, p) in [pair.before, pair.after].enumerated() {
        let v = CGRect(x: viewport.minX + CGFloat(i) * (w + 12), y: viewport.minY + 22, width: w, height: viewport.height - 22), r = rect(p, looks[k] ?? Look(), v)
        put(p, r, clip: v, &keep)
        pages[p.id]?.isHidden = false
        placed.append((p, r))
        captions[i].frame = CGRect(x: v.minX, y: viewport.minY - 2, width: w, height: 22)
      }
    } else {
      let to = rect(c, look, viewport)
      var r = blend.map { b in CGRect(x: mix(b.from.minX, to.minX, b.t), y: mix(b.from.minY, to.minY, b.t), width: mix(b.from.width, to.width, b.t), height: mix(b.from.height, to.height, b.t)) } ?? to
      r.origin.x += shift
      let clip = shift == 0 ? viewport : CGRect(x: 0, y: viewport.minY, width: bounds.width, height: viewport.height)
      put(c, r, clip: clip, &keep)
      placed.append((c, r.offsetBy(dx: -shift, dy: 0)))
      // Both sides are ready, so switching takes no time.
      if let pair {
        let other = pair.before.id == c.id ? pair.after : pair.before
        put(other, rect(other, look, viewport), clip: viewport, &keep)
        pages[other.id]?.isHidden = true
      }
      pages[c.id]?.isHidden = false
      if shift != 0, let s = stage.review.neighbour(shift < 0 ? 1 : -1), let n = s.latest {
        var q = rect(n, looks[n.id] ?? opening(n), viewport)
        q.origin.x += shift + (shift < 0 ? 1 : -1) * (viewport.width + 12)
        put(n, q, clip: clip, &keep)
        pages[n.id]?.isHidden = false
      }
      if !stage.fixing, pair == nil {
        for d in [1, 2, -1] { if let n = stage.review.neighbour(d)?.latest { _ = stage.images.image(n, d == 2 ? .small : .full) } }
      }
    }
    for (id, p) in pages where !keep.contains(id) { p.removeFromSuperview(); pages[id] = nil }
    captions.forEach { $0.isHidden = !both }
    layoutHint(c)
    layoutBar()
    layoutMarks()
  }
  private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

  private func put(_ c: Capture, _ r: CGRect, clip: CGRect, _ keep: inout Set<String>) {
    let p = pages[c.id] ?? Page(c)
    if p.superview == nil { media.addSubview(p); pages[c.id] = p }
    let img = stage.images.image(c, .full)
    if img == nil, stage.images.isMissingOrWithheld(c) { p.clear() } else { p.show(img) }
    p.attach(stage.playback.players[c.id]) { [weak self] in self?.setNeedsLayout() }
    p.place(r, clip: clip, shadow: clip.insetBy(dx: -1, dy: -1).contains(r))
    keep.insert(c.id)
  }

  /// Clears cached image layers on pages whose local files were removed.
  func clearPages(for keys: Set<String>) {
    for p in pages.values {
      let fk = Files.key(p.capture.media, nil), sk = Files.key(p.capture.media, Files.small)
      let hit = keys.isEmpty || (p.capture.kind == .video ? keys.contains(sk) || keys.contains(fk) : keys.contains(fk))
      if hit {
        if p.capture.kind == .video ? keys.contains(sk) || keys.isEmpty : true { p.clear() }
        if keys.contains(fk) || keys.isEmpty { p.attach(nil) }
      }
    }
    if let g = grabbed, let p = pages[g.capture], keys.isEmpty || keys.contains(Files.key(p.capture.media, nil)) { grabbed = nil }
    setNeedsLayout()
  }

  /// Another capture is on show.
  private func cameTo(_ k: String) {
    let old = placed.first.flatMap { pages[$0.capture.id] }
    (blend, closeUp) = (nil, nil)
    stopMotion()
    defer { showing = k; arriving = nil }
    guard let forward = arriving, !UIAccessibility.isReduceMotionEnabled, let old, let c = stage.shown, old.capture.id != c.id else { return }
    // A short step in the direction of travel.
    let ghost = old.snapshotView(afterScreenUpdates: false) ?? UIView()
    ghost.frame = old.frame
    insertSubview(ghost, belowSubview: media)
    let d: CGFloat = forward ? -18 : 18, m = Tokens.step
    media.transform = CGAffineTransform(translationX: -d, y: 0)
    media.alpha = 0
    let a = UIViewPropertyAnimator(duration: m.duration, controlPoint1: CGPoint(x: CGFloat(m.x1), y: CGFloat(m.y1)), controlPoint2: CGPoint(x: CGFloat(m.x2), y: CGFloat(m.y2))) {
      self.media.transform = .identity
      self.media.alpha = 1
      ghost.alpha = 0
      ghost.transform = CGAffineTransform(translationX: d, y: 0)
    }
    a.addCompletion { _ in ghost.removeFromSuperview() }
    CATransaction.setDisableActions(false)
    a.startAnimation()
    CATransaction.setDisableActions(true)
  }

  /// Keeps the mark in view that the reviewer writes about.
  private func updateCloseUp(_ c: Capture) {
    let half: String? = if stage.halfSheet, case .note(let id) = stage.sheet { id } else { nil }
    guard let id = stage.review.writing?.note ?? half, stage.hand == .look, let n = stage.review.note(id), n.captureId == c.id, let b = bounds(of: n.marks) else {
      if closeUp != nil { glide(); closeUp = nil }
      return
    }
    let k = "\(stage.desk.real(id)) \(n.marks.count) \(Int(viewport.height))"
    guard closeUp?.key != k else { return }
    let f = fit(c, viewport), full = CGSize(width: CGFloat(c.width), height: CGFloat(c.height)), now = size(c, look, viewport).width / full.width
    // Large enough to read, and still with some air around the mark.
    let air = min((viewport.width - 48) / max(1, b.width * full.width), (viewport.height - 48) / max(1, b.height * full.height))
    let s = max(f, min(max(now, viewport.width / full.width), air))
    glide()
    closeUp = (k, Look(mode: s <= f * 1.002 ? .fit : .free, scale: s / f, x: b.midX, y: b.midY))
  }

  /// Once on each phone, under the first capture that is small on this screen.
  private func layoutHint(_ c: Capture) {
    let r = shownRect
    let fits = c.kind == .image && look.mode == .fit && r.height < viewport.height * 0.6 && viewport.height > 300 && stage.hand == .look && stage.review.writing == nil && stage.pair == nil && !stage.fixing && shift == 0
    guard fits, stage.canJudge, !UserDefaults.standard.bool(forKey: "zoomHint") else { hint.isHidden = true; return }
    hint.isHidden = false
    hint.frame = CGRect(x: viewport.minX, y: r.maxY + 14, width: viewport.width, height: ceil(hint.font.lineHeight))
    guard hintTimer == nil else { return }
    hintTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.zoomKnown() } }
  }
  private func zoomKnown() {
    guard hintTimer != nil else { return }
    hintTimer?.invalidate()
    hintTimer = nil
    UserDefaults.standard.set(true, forKey: "zoomHint")
    setNeedsLayout()
  }

  private func layoutBar() {
    let r = shownRect
    guard r.height > viewport.height + 1 else { bar.opacity = 0; return }
    let h = max(24, viewport.height * viewport.height / r.height), part = (viewport.minY - r.minY) / (r.height - viewport.height)
    bar.frame = CGRect(x: viewport.maxX - 6, y: viewport.minY + (viewport.height - h) * min(max(part, 0), 1), width: 3, height: h)
  }
  private func flashBar() {
    guard shownRect.height > viewport.height + 1 else { return }
    atOnce { bar.opacity = 0.8 }
    barTimer?.invalidate()
    barTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.bar.opacity = 0 } }
  }

  // MARK: marks

  private func layoutMarks() {
    let path = CGMutablePath(), lead = CGMutablePath(), chosen = CGMutablePath()
    var taken: [CGRect] = [], used: Set<String> = []
    /// Notes about nearly the same spot. The first ones get pins, the rest share a count.
    var groups: [(at: CGPoint, shown: Int, more: [String])] = []
    hits = []
    let room = viewport.insetBy(dx: 2, dy: 2)

    /// The closest free place, far enough from the others to hit it with a finger.
    func place(_ c: CGPoint, _ z: CGSize) -> CGRect {
      let x = min(max(c.x, room.minX + z.width / 2), room.maxX - z.width / 2), y = min(max(c.y, room.minY + z.height / 2), room.maxY - z.height / 2)
      return CGRect(x: x - z.width / 2, y: y - z.height / 2, width: z.width, height: z.height)
    }
    func isFree(_ r: CGRect) -> Bool { !taken.contains { $0.insetBy(dx: -10, dy: -10).intersects(r) } }
    func free(_ c: CGPoint, _ z: CGSize) -> CGRect? {
      let ring: [(CGFloat, CGFloat)] = [(1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1)]
      let steps: [(CGFloat, CGFloat)] = [44, 88, 132].flatMap { k in ring.map { ($0.0 * k, $0.1 * k) } }
      return ([(0, 0)] + steps).lazy.map { place(CGPoint(x: c.x + $0.0, y: c.y + $0.1), z) }.first(where: isFree)
    }
    /// Everything that is drawn, to keep the numbers off it.
    var drawn: [(note: String, index: Int, path: CGPath, box: CGRect, closed: Bool)] = []
    /// A place beside a mark where its number covers neither a mark nor another number, and what it belongs to when it is a little further off.
    func corner(_ n: Note, _ m: Mark, _ r: CGRect, _ z: CGSize) -> (at: CGRect, from: CGPoint?)? {
      let p = MarkShape.pin(m, in: r), b = m.bounds, c = CGPoint(x: r.minX + b.midX * r.width, y: r.minY + b.midY * r.height)
      let ways: [(x: CGFloat, y: CGFloat)] = [(1, -1), (-1, -1), (1, 1), (-1, 1), (1, 0), (-1, 0), (0, -1), (0, 1)]
      // Each way out from the mark: where it starts, and how far the number stands off.
      var from: [CGPoint], off = CGSize(width: z.width / 2 + 4, height: z.height / 2 + 4), round = false
      switch m {
      case .point: (from, off, round) = (ways.map { _ in CGPoint(x: p.x - 13, y: p.y + 13) }, CGSize(width: max(13, z.width / 2 + 1), height: 13), true)
      case .arrow, .pen: from = ways.map { _ in p }
      case .box: from = ways.map { CGPoint(x: c.x + $0.x * abs(p.x - c.x), y: c.y + $0.y * abs(p.y - c.y)) }
      case .ellipse(let e): from = ways.map { w in
        let k = w.x * w.y == 0 ? 0.5 : 0.354
        return CGPoint(x: c.x + w.x * e.w * r.width * k, y: c.y + w.y * e.h * r.height * k)
      }
      }
      // Away from the rest of an arrow or a line first.
      let near = switch m {
      case .arrow, .pen: (0..<4).sorted { a, b in ways[a].x * (p.x - c.x) + ways[a].y * (p.y - c.y) > ways[b].x * (p.x - c.x) + ways[b].y * (p.y - c.y) }
      default: Array(0..<4)
      }
      func clear(_ q: CGRect, inside: Bool) -> Bool {
        isFree(q) && !drawn.contains { d in
          guard d.box.insetBy(dx: -4, dy: -4).intersects(q), !(round && d.note == n.id && d.index == 0) else { return false }
          let area = CGPath(rect: q, transform: nil)
          return d.path.copy(strokingWithWidth: 7, lineCap: .round, lineJoin: .round, miterLimit: 1).intersects(area) || !inside && d.closed && d.path.intersects(area)
        }
      }
      // Further off a line leads to the mark. That covers least when it is level, and most writing starts on the left.
      let far = (Array(4..<8) + near).flatMap { w in (1...3).map { $0 * ways.count + w } }, last = self.corner[n.id]
      // Close by comes before further off, and off what is marked before on it.
      for inside in [false, true] {
        for k in [near, far] {
          for i in (last.map { l in k.contains(l) ? [l] : [] } ?? []) + k {
            let w = ways[i % ways.count], f = from[i % ways.count], more = [CGFloat(0), 12, 28, 48][i / ways.count]
            let q = place(CGPoint(x: f.x + w.x * (off.width + more), y: f.y + w.y * (off.height + more)), z)
            if clear(q, inside: inside) { self.corner[n.id] = i; return (q, i < ways.count ? nil : f) }
          }
        }
      }
      return nil
    }
    func pin(_ id: String, _ text: String, _ r: CGRect, _ fill: UIColor, chosen: Bool, more: [String] = []) -> Pin {
      let p = pins[id] ?? Pin(id)
      if p.superview == nil { pinBox.addSubview(p); pins[id] = p }
      p.more = more
      p.frame = r.insetBy(dx: -3, dy: -3)
      p.set(text, fill: fill, chosen: chosen)
      used.insert(id)
      taken.append(r)
      hits.append((p, r.insetBy(dx: min(0, (r.width - 44) / 2), dy: min(0, (r.height - 44) / 2))))
      return p
    }

    let moves = if case .move = stage.hand { true } else { false }
    let hiding = stage.marksHidden && stage.review.writing == nil && !moves
    if !hiding, shift == 0 {
      for (c, r) in placed {
        // The marks belong to how it was before.
        if stage.fixing, let p = stage.pair, c.id == p.after.id { continue }
        let writing = (stage.review.writing?.note).map(stage.desk.real), selected = stage.review.selected.map(stage.desk.real)
        var numbered: [(note: Note, first: Mark)] = []
        drawn = []
        for n in stage.marked(on: c) {
          if case .move(let id) = stage.hand, stage.desk.real(id) != n.id { continue }
          var seen = false
          var marks = n.marks
          if let m = moving, m.note == n.id { marks[m.index] = m.now }
          for (i, m) in marks.enumerated() {
            let s = MarkShape.stroke(m, in: r)
            seen = seen || s.boundingBox.intersects(room)
            path.addPath(s)
            let closed = switch m { case .box, .ellipse: true; default: false }
            drawn.append((n.id, i, s, s.boundingBox, closed))
            if case .move = stage.hand, stage.movingMark == i { chosen.addRect(s.boundingBox.insetBy(dx: -9, dy: -9)) }
          }
          // The number of the note at hand is in the text box, and here it would only be in the way. A bare point is hard to see without it.
          let atHand = moves || n.id == writing
          if let first = marks.first, seen, !atHand || marks.allSatisfy({ if case .point = $0 { true } else { false } }) { numbered.append((n, first)) }
        }
        for (n, first) in numbered {
          let p = MarkShape.pin(first, in: r), open = n.id == selected || n.id == writing
          if let g = groups.firstIndex(where: { $0.at.distance(p) < 40 }) {
            if groups[g].shown >= 2, !open { groups[g].more.append(n.id); continue }
            groups[g].shown += 1
          } else { groups.append((p, 1, [])) }
          let text = Change.isNew(n.id) ? "" : String(n.id.dropFirst())
          let beside = corner(n, first, r, Pin.size(text))
          guard let at = beside?.at ?? free(p, Pin.size(text)) else {
            groups[groups.firstIndex { $0.at.distance(p) < 40 }!].more.append(n.id)
            continue
          }
          if let f = beside?.from {
            lead.move(to: CGPoint(x: at.midX, y: at.midY))
            lead.addLine(to: f)
          } else if beside == nil, hypot(at.midX - p.x, at.midY - p.y) > 16 {
            var tip = p
            if case .point = first { tip = CGPoint(x: p.x - 13, y: p.y + 13) }
            lead.move(to: CGPoint(x: at.midX, y: at.midY))
            lead.addLine(to: tip)
          }
          let v = pin(n.id, text, at, n.status == .resolved ? Tokens.resolvedPin.ui : Tokens.pin.ui, chosen: open)
          let id = n.id
          v.open = { [weak self] in self?.open(id) }
          v.isAccessibilityElement = true
          v.accessibilityTraits = .button
          v.accessibilityLabel = "Note \(text.isEmpty ? "not sent yet" : text), \(first.title), \(n.status.title). \(n.body)"
        }
      }
      for g in groups where !g.more.isEmpty {
        let text = "+\(g.more.count)", z = CGSize(width: max(28, 15 + CGFloat(text.count) * 7), height: 23), r = free(g.at, z) ?? CGRect(x: g.at.x - z.width / 2, y: g.at.y - z.height / 2, width: z.width, height: z.height)
        lead.move(to: CGPoint(x: r.midX, y: r.midY))
        lead.addLine(to: g.at)
        let v = pin("+\(g.more[0])", text, r, .white, chosen: false, more: g.more), ids = g.more
        v.open = { [weak self] in self?.stage.sheet = .pile(ids) }
        v.isAccessibilityElement = true
        v.accessibilityTraits = .button
        v.accessibilityLabel = "\(g.more.count) more notes here"
      }
    }
    if let d = drawing, let m = mark(d) { path.addPath(MarkShape.stroke(m, in: d.rect)) }
    // A mark on the very edge may reach over it, but not where the capture itself is cut off.
    let whole = placed.reduce(viewport) { $0.union($1.rect) }
    let clip = CGPath(rect: viewport.insetBy(dx: whole.width > viewport.width + 1 ? 0 : -4, dy: whole.height > viewport.height + 1 ? 0 : -4), transform: nil)
    if ink.mask == nil { ink.mask = CAShapeLayer() }
    (ink.mask as? CAShapeLayer)?.path = clip
    ink.frame = bounds
    inks.forEach { $0.path = path }
    leads.forEach { $0.path = lead }
    hot.path = chosen
    for (id, p) in pins where !used.contains(id) { p.removeFromSuperview(); pins[id] = nil }
  }

  private func open(_ id: String) {
    guard stage.hand == .look, stage.review.writing == nil, !stage.fixing else { return }
    stage.review.selected = id
    (stage.halfSheet, stage.sheet) = (true, .note(id))
  }

  // MARK: touches

  private enum Doing { case nothing, paging, panning, drawing, moving }
  private var doing = Doing.nothing

  private struct Drawing {
    var tool: Tool, capture: Capture, rect: CGRect
    var from, at: CGPoint
    var points: [CGPoint]
    var far: CGFloat = 0
    /// Where the finger and the mark were when it went into fine mode. From then on the mark moves a third as far.
    var fine: (finger: CGPoint, mark: CGPoint)?
  }
  private var drawing: Drawing?
  private var moving: (note: String, index: Int, was: Mark, now: Mark, rect: CGRect, from: CGPoint)?
  private var hold: (at: CGPoint, timer: Timer)?
  private var finger = CGPoint.zero

  override var startsAtOnce: Bool { if case .draw = stage.hand { true } else { false } }
  override func touched() {
    freeze()
    if shift != 0 { shift = 0; setNeedsLayout() }
  }

  override func began(at p: CGPoint, toward d: CGPoint) {
    guard let c = stage.shown else { doing = .nothing; return }
    let r = shownRect
    finger = p
    switch stage.hand {
    case .draw:
      guard r.intersection(viewport).insetBy(dx: -8, dy: -8).contains(p), stage.canJudge else { doing = .nothing; return }
      let q = inside(p, r)
      stage.marksHidden = false
      doing = .drawing
      drawing = Drawing(tool: stage.tool, capture: c, rect: r, from: q, at: q, points: [q])
      watch(p)
      showLoupe()
      setNeedsLayout()
    case .move(let id):
      if let n = stage.review.note(id), let i = nearest(p, n, r) {
        stage.movingMark = i
        doing = .moving
        moving = (n.id, i, n.marks[i], n.marks[i], r, p)
      } else { doing = .panning }
    case .look:
      let free = !stage.fixing && !stage.comparing && stage.review.writing == nil
      doing = free && r.width <= viewport.width + 1 && abs(d.x) >= 1.5 * abs(d.y) ? .paging : .panning
      if doing == .paging { stage.playback.pause() }
    }
  }

  override func moved(to p: CGPoint, touch: UITouch, event: UIEvent?) {
    let d = CGPoint(x: p.x - finger.x, y: p.y - finger.y)
    finger = p
    switch doing {
    case .nothing: break
    case .paging:
      let dx = p.x - start.x, there = stage.review.neighbour(dx < 0 ? 1 : -1) != nil
      shift = there ? dx : dx * 0.18
      setNeedsLayout()
    case .panning: pan(d)
    case .drawing:
      guard var w = drawing else { return }
      if w.tool == .pen {
        for t in event?.coalescedTouches(for: touch) ?? [touch] {
          let q = inside(t.location(in: self), w.rect)
          if w.points.last.map({ $0.distance(q) >= 1.5 }) ?? true { w.points.append(q) }
        }
        w.at = w.points.last ?? w.at
      } else if let f = w.fine {
        w.at = inside(CGPoint(x: f.mark.x + (p.x - f.finger.x) / 3, y: f.mark.y + (p.y - f.finger.y) / 3), w.rect)
      } else { w.at = inside(p, w.rect) }
      w.far = max(w.far, w.from.distance(w.at))
      drawing = w
      if let h = hold, h.at.distance(p) > 4 { watch(p) }
      showLoupe()
      setNeedsLayout()
    case .moving:
      guard var m = moving else { return }
      let b = m.was.bounds
      let dx = min(max((p.x - m.from.x) / m.rect.width, -b.x), 1 - b.x - b.w), dy = min(max((p.y - m.from.y) / m.rect.height, -b.y), 1 - b.y - b.h)
      m.now = m.was.moved(dx: Double(dx), dy: Double(dy))
      moving = m
      let mark = m.now
      loupe.show(finger: p, point: p, rect: m.rect, image: still(of: stage.shown), path: { MarkShape.stroke(mark, in: $0) }, room: safe)
      setNeedsLayout()
    }
  }

  override func ended(at p: CGPoint, speed v: CGPoint) {
    let was = doing
    doing = .nothing
    endHold()
    loupe.hide()
    switch was {
    case .nothing: break
    case .paging: endPaging(v)
    case .panning: coast(clampedSpeed(v)) { [weak self] d in self?.pan(d) ?? false }
    case .drawing:
      guard let d = drawing else { return }
      drawing = nil
      setNeedsLayout()
      guard let m = mark(d) else { return }
      light.impactOccurred()
      stage.add(m, on: d.capture)
    case .moving:
      guard let m = moving else { return }
      moving = nil
      if m.now != m.was, var marks = stage.review.note(m.note)?.marks, marks.indices.contains(m.index) {
        marks[m.index] = m.now
        stage.review.set(marks: marks, on: m.note, name: "Move Mark")
      }
      setNeedsLayout()
    }
  }
  override func cancelled() {
    endHold()
    loupe.hide()
    (drawing, moving, doing) = (nil, nil, .nothing)
    shift = 0
    setNeedsLayout()
  }

  private func endPaging(_ v: CGPoint) {
    let w = viewport.width, dx = shift, by = dx < 0 ? 1 : -1
    let far = abs(dx) >= 0.22 * w || abs(v.x) >= 600 && v.x * dx > 0 && abs(dx) >= 24
    let go = far && stage.review.neighbour(by) != nil, to = go ? (dx < 0 ? -1 : 1) * (w + 12) : 0
    ease(Tokens.step) { [weak self] t in
      guard let self else { return }
      shift = dx + (to - dx) * t
      setNeedsLayout()
    } end: { [weak self] in
      guard let self else { return }
      shift = 0
      if go, let s = stage.review.neighbour(by) {
        stage.playback.select(nil)
        stage.rangeNote = nil
        stage.review.go(to: s.id)
        tick.selectionChanged()
        UIAccessibility.post(notification: .pageScrolled, argument: s.fullTitle)
      }
      setNeedsLayout()
    }
  }

  private func clampedSpeed(_ v: CGPoint) -> CGPoint { CGPoint(x: shownRect.width > viewport.width ? v.x : 0, y: shownRect.height > viewport.height ? v.y : 0) }
  /// False when there is nowhere left to go.
  @discardableResult private func pan(_ d: CGPoint) -> Bool {
    guard let c = stage.shown, !placed.isEmpty, !(stage.paired && stage.canPair) else { return false }
    let r = shownRect, z = r.offsetBy(dx: r.width > viewport.width ? d.x : 0, dy: r.height > viewport.height ? d.y : 0)
    var l = look(at: z, c, viewport)
    if look.mode == .width { l.mode = .width }
    let to = rect(c, l, viewport)
    guard abs(to.minX - r.minX) > 0.01 || abs(to.minY - r.minY) > 0.01 else { return false }
    look = l
    placed[0].rect = to
    flashBar()
    setNeedsLayout()
    return true
  }
  override func zoomed(by k: CGFloat, from a: CGPoint, to b: CGPoint) {
    guard let c = stage.shown, !placed.isEmpty, !(stage.paired && stage.canPair) else { return }
    look = look(at: scaled(shownRect, by: k, from: a, to: b, c), c, viewport)
    placed[0].rect = rect(c, look, viewport)
    setNeedsLayout()
  }

  override func tapped(at p: CGPoint) {
    if case .move(let id) = stage.hand {
      if let n = stage.review.note(id) { stage.movingMark = nearest(p, n, shownRect); setNeedsLayout() }
      return
    }
    guard stage.hand == .look, stage.review.writing == nil else { return }
    if let h = hits.filter({ $0.rect.contains(p) }).min(by: { $0.pin.center.distance(p) < $1.pin.center.distance(p) }) { h.pin.open() }
  }
  override func doubleTapped(at p: CGPoint) {
    zoomKnown()
    guard let c = stage.shown, stage.hand == .look, shownRect.contains(p), !(stage.paired && stage.canPair) else { return }
    if look.mode != .fit { return fitWhole() }
    let to = scaled(shownRect, by: 2.5, from: p, to: p, c)
    glide()
    look = look(at: to, c, viewport)
  }

  // MARK: drawing

  private func inside(_ p: CGPoint, _ r: CGRect) -> CGPoint { CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY)) }

  private func mark(_ d: Drawing) -> Mark? {
    func n(_ p: CGPoint) -> Pt { Pt(Double((p.x - d.rect.minX) / d.rect.width), Double((p.y - d.rect.minY) / d.rect.height)) }
    if d.tool == .pin { return .point(n(d.at)) }
    guard d.far >= 4 else { return .point(n(d.from)) }
    let a = n(d.from), b = n(d.at), box = URect(x: min(a.x, b.x), y: min(a.y, b.y), w: abs(a.x - b.x), h: abs(a.y - b.y))
    switch d.tool {
    case .pin: return nil
    case .box: return .box(box)
    case .ellipse: return .ellipse(box)
    case .arrow: return .arrow(from: a, to: b)
    case .pen: return .pen(d.points.map(n))
    }
  }

  /// A finger that rests for a moment wants to be more exact.
  private func watch(_ p: CGPoint) {
    endHold()
    hold = (p, Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, var d = self.drawing, d.tool != .pen, d.fine == nil else { return }
        d.fine = (self.finger, d.at)
        self.drawing = d
        self.tick.selectionChanged()
      }
    })
  }
  private func endHold() { hold?.timer.invalidate(); hold = nil }

  private func still(of c: Capture?) -> CGImage? { c.flatMap { grabbed?.capture == $0.id && grabbed?.time == stage.playback.time ? grabbed?.image : stage.images.image($0, .full) } }
  /// The frame of a video that is on show, as a picture for the loupe.
  private var grabbed: (capture: String, time: Double, image: CGImage)?
  func grabFrame() {
    guard let c = stage.shown, c.kind == .video, let u = stage.desk.files.local(c) else { return }
    let t = stage.playback.time
    Task { if let i = await Task.detached(operation: { Media.frame(u, at: t, maxPixel: 1600) }).value { grabbed = (c.id, t, i) } }
  }

  private func showLoupe() {
    guard let d = drawing else { return }
    loupe.show(finger: finger, point: d.at, rect: d.rect, image: still(of: d.capture), path: { [mark] r in mark(d).map { MarkShape.stroke($0, in: r) } }, room: safe)
  }

  /// The mark of a note that is close enough to a finger.
  private func nearest(_ p: CGPoint, _ n: Note, _ r: CGRect) -> Int? {
    func gap(_ m: Mark) -> CGFloat {
      let s = MarkShape.stroke(m, in: r)
      if case .box = m, s.contains(p) { return 0 }
      if case .ellipse = m, s.contains(p) { return 0 }
      if case .point(let c) = m { return CGPoint(x: r.minX + c.x * r.width, y: r.minY + c.y * r.height).distance(p) }
      return [6, 14, 24, 34, 44].first { s.copy(strokingWithWidth: $0, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p) }.map { $0 / 2 } ?? .infinity
    }
    let near = n.marks.indices.map { ($0, gap(n.marks[$0])) }.filter { $0.1 <= 22 }.sorted { $0.1 < $1.1 }
    // Tapping again goes on to the one underneath.
    if near.count > 1, near[0].0 == stage.movingMark, near[1].1 - near[0].1 < 1 { return near[1].0 }
    return near.first?.0
  }

  /// Where the capture is, for flying to the map and back.
  var captureFrame: CGRect { shownRect }
  func target(for c: Capture) -> CGRect { rect(c, looks[c.id] ?? opening(c), viewport) }

  // MARK: accessibility

  private lazy var picture = Picture(accessibilityContainer: self)
  /// The second capture when two are next to each other.
  private lazy var other = Picture(accessibilityContainer: self)
  override var accessibilityElements: [Any]? {
    get {
      // While going through fixes the capture on show belongs to the note, whatever screen was open before.
      guard let c = stage.shown, let s = stage.review.ws?.screen(c.screenId) else { return [] }
      let two = stage.paired && stage.canPair && placed.count == 2
      picture.accessibilityFrameInContainerSpace = (two ? placed[0].rect : shownRect).intersection(viewport)
      picture.accessibilityTraits = .image
      let all = stage.review.reviewable, i = all.firstIndex { $0.id == s.id }.map { ", screen \($0 + 1) of \(all.count)" } ?? ""
      let name = [stage.review.ws?.flow(of: s)?.name, s.title, s.state].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") + i + ", \(s.verdict.title)"
      picture.accessibilityLabel = name + (stage.pair == nil ? "" : two || stage.shownSide == .before ? ", before" : ", after")
      picture.canvas = self
      func does(_ name: String, _ run: @escaping () -> Void) -> UIAccessibilityCustomAction { UIAccessibilityCustomAction(name: name) { _ in run(); return true } }
      picture.accessibilityCustomActions =
        (stage.fixing || c.id.isEmpty ? [] : [
          does("Previous screen") { [stage] in stage.step(-1) }, does("Next screen") { [stage] in stage.step(1) },
          does("Next unreviewed") { [stage] in if let s = stage.review.nextUnreviewed { stage.go(to: s.id) } }, does("Add screen note") { [stage] in stage.addScreenNote() },
        ]) + [does("Fit") { [weak self] in self?.fitWhole() }, does("Fit width") { [weak self] in self?.fitWidth() }, does("Zoom in") { [weak self] in self?.zoom(by: 1.25) }, does("Zoom out") { [weak self] in self?.zoom(by: 0.8) }]
      guard two else { return [picture] + hits.map(\.pin) }
      (other.accessibilityFrameInContainerSpace, other.accessibilityTraits, other.accessibilityLabel) = (placed[1].rect.intersection(viewport), .image, name + ", after")
      (other.canvas, other.accessibilityCustomActions) = (self, picture.accessibilityCustomActions)
      return [picture] + hits.map(\.pin) + [other]
    }
    set {}
  }
  fileprivate func scroll(_ d: UIAccessibilityScrollDirection) -> Bool {
    switch d {
    case .up: pan(CGPoint(x: 0, y: viewport.height * 0.8))
    case .down: pan(CGPoint(x: 0, y: -viewport.height * 0.8))
    case .left, .next: pan(CGPoint(x: -viewport.width * 0.8, y: 0))
    case .right, .previous: pan(CGPoint(x: viewport.width * 0.8, y: 0))
    @unknown default: false
    }
  }
}

private final class Picture: UIAccessibilityElement {
  weak var canvas: CanvasView?
  override func accessibilityScroll(_ d: UIAccessibilityScrollDirection) -> Bool { MainActor.assumeIsolated { canvas?.scroll(d) ?? false } }
}

extension Mark {
  var title: String { switch self { case .point: "Pin"; case .box: "Rectangle"; case .ellipse: "Ellipse"; case .arrow: "Arrow"; case .pen: "Drawing" } }
}
