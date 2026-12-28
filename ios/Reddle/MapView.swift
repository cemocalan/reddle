import ReddleCore
import ReddleLink
import UIKit

/// The whole version at a glance: a row of screens per flow, and how they lead to each other.
@MainActor final class MapView: TouchSurface {
  struct Camera: Equatable {
    /// Points on screen per map point, and where the map's origin is.
    var s: CGFloat, x: CGFloat, y: CGFloat
    func at(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * s + x, y: p.y * s + y) }
    func at(_ r: CGRect) -> CGRect { CGRect(x: r.minX * s + x, y: r.minY * s + y, width: r.width * s, height: r.height * s) }
  }
  /// From here on captions fit under the screens.
  private static let near: CGFloat = 0.55

  private unowned let stage: Stage
  private(set) var map = MapLayout(nil)
  private var version = "", drawn: Workspace?
  private var cam: Camera?
  /// Nobody moved the map yet, so it may be placed again when there is more or less room.
  private enum Placed { case opening, whole }
  private var placed: Placed?
  private let grid = Grid(), wires = CAShapeLayer(), heads = CAShapeLayer(), hotWire = CAShapeLayer(), outline = CAShapeLayer(), thumbs = UIView(), over = UIView(), veil = CAGradientLayer()
  private var pages: [String: Page] = [:]
  private var shapes: [String: CAShapeLayer] = [:]
  private var labels: [String: UILabel] = [:]
  private var dots: [String: CALayer] = [:]
  private var elements: [UIAccessibilityElement] = []

  var viewport = CGRect.zero { didSet { if viewport != oldValue { viewportChanged(oldValue) } } }

  init(stage: Stage) {
    self.stage = stage
    super.init(frame: .zero)
    grid.isUserInteractionEnabled = false
    addSubview(grid)
    for (l, w) in [(wires, 1.5), (hotWire, 2.5), (heads, 0.0)] as [(CAShapeLayer, CGFloat)] { (l.fillColor, l.lineWidth) = (nil, w); layer.addSublayer(l) }
    for v in [thumbs, over] { v.isUserInteractionEnabled = false; addSubview(v) }
    (outline.fillColor, outline.lineWidth) = (nil, 2)
    over.layer.addSublayer(outline)
    // The map runs to the edges, but not through the words of the header.
    veil.locations = [0, 0.86, 1]
    layer.addSublayer(veil)
    clipsToBounds = true
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: MapView, _) in v.setNeedsLayout() }
  }
  required init?(coder: NSCoder) { fatalError() }

  // MARK: camera

  private var fitted: Camera {
    let b = map.bounds, v = viewport.insetBy(dx: 12, dy: 12)
    func fit(_ left: CGFloat, cap: CGFloat) -> CGFloat { min(cap, (v.width - left) / max(1, b.width), v.height / max(1, b.height)) }
    var s = fit(0, cap: 1.2), left: CGFloat = 0
    // The names of the flows stand next to the graph when it is this small.
    if s < MapView.near { left = namesWidth; s = fit(left, cap: 1.2) }
    return Camera(s: s, x: v.minX + left + (v.width - left - b.width * s) / 2 - b.minX * s, y: v.midY - b.midY * s)
  }
  /// How much room the names of the flows take beside a small map.
  private var namesWidth: CGFloat {
    let widest = map.headings.map { ($0.name as NSString).size(withAttributes: [.font: Tokens.caption.ui]).width }.max() ?? 0
    return widest == 0 ? 0 : min(128, ceil(widest) + 1) + 20 + 18  // the gap, and the dot of a note
  }
  private var opening: Camera {
    let f = fitted
    guard f.s < MapView.near, let r = selectedNode ?? map.order.first.flatMap({ map.nodes[$0] }) else { return f }
    return centred(CGPoint(x: r.midX, y: r.midY), 0.75)
  }
  private func centred(_ p: CGPoint, _ s: CGFloat) -> Camera { clamped(Camera(s: s, x: viewport.midX - p.x * s, y: viewport.midY - p.y * s)) }
  private var selectedNode: CGRect? { stage.review.screenId.flatMap { map.nodes[$0] } }

  private func clamped(_ c: Camera) -> Camera {
    var c = c
    c.s = min(max(c.s, min(fitted.s, 0.1)), 8)
    let b = c.at(map.bounds), v = viewport
    c.x += max(0, v.minX + 48 - b.maxX) - max(0, b.minX - (v.maxX - 48))
    c.y += max(0, v.minY + 48 - b.maxY) - max(0, b.minY - (v.maxY - 48))
    return c
  }
  private func move(to c: Camera, animated: Bool = true) {
    let to = clamped(c)
    placed = nil
    guard animated, let from = cam, window != nil else { cam = to; remember(); return setNeedsLayout() }
    ease(Tokens.flight) { [weak self] t in
      // Zooming feels even when the logarithm of the scale changes evenly.
      let s = exp(log(from.s) + (log(to.s) - log(from.s)) * t), k = abs(to.s - from.s) < 1e-4 ? t : (s - from.s) / (to.s - from.s)
      self?.cam = Camera(s: s, x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)
      self?.setNeedsLayout()
    } end: { [weak self] in self?.remember() }
  }
  private func remember() {
    guard let c = cam else { return }
    stage.review.mapCamera = Review.Camera(scale: c.s, x: (viewport.midX - c.x) / c.s, y: (viewport.midY - c.y) / c.s)
  }
  private func viewportChanged(_ old: CGRect) {
    defer { setNeedsLayout() }
    guard var c = cam, old != .zero else { return }
    if let placed { stopMotion(); cam = placed == .whole ? fitted : opening; return }
    let seen = selectedNode.map { old.intersects(c.at($0)) } ?? false
    c.x += viewport.midX - old.midX
    c.y += viewport.midY - old.midY
    cam = clamped(c)
    if seen { showSelected() }
  }

  func fitWhole() { move(to: fitted); placed = .whole }
  func zoom(by k: CGFloat) {
    guard let c = cam else { return }
    let m = CGPoint(x: viewport.midX, y: viewport.midY)
    move(to: Camera(s: c.s * k, x: m.x - (m.x - c.x) * k, y: m.y - (m.y - c.y) * k))
  }
  func centre(on n: Note) {
    adopt()
    let p: CGPoint? =
      if let id = n.linkId { map.wires.first { $0.id == id }?.labelAt } else if let id = n.flowId { map.headings.first { $0.id == id }.map { CGPoint(x: $0.at.x + 80, y: $0.middle) } } else if let id = n.screenId {
        map.nodes[id].map { CGPoint(x: $0.midX, y: $0.midY) }
      } else { nil }
    if let p { move(to: centred(p, max(cam?.s ?? 0.75, 0.6))) } else { fitWhole() }
  }
  /// Moves just enough to have the selected screen in view.
  func showSelected() {
    adopt()
    guard let r = selectedNode, var c = cam else { return }
    var a = c.at(r)
    // Its name stands below it.
    if let l = stage.review.screenId.flatMap({ labels["t\($0)"] }) { a.size = CGSize(width: max(a.width, min(l.intrinsicContentSize.width, l.frame.width)), height: a.height + 30) }
    a = a.insetBy(dx: -12, dy: -12)
    let v = viewport
    c.x += max(0, v.minX - a.minX) - max(0, a.maxX - v.maxX)
    c.y += max(0, v.minY - a.minY) - max(0, a.maxY - v.maxY)
    cam = c
  }
  /// Where a screen is right now.
  func frame(of id: String) -> CGRect? { cam.flatMap { c in map.nodes[id].map(c.at) } }

  // MARK: layout

  private func adopt() {
    guard let ws = stage.review.ws, viewport.width > 40 else { return }
    if ws.version.id != version { (version, cam, placed) = (ws.version.id, nil, nil) }
    if ws.screens != drawn?.screens || ws.links != drawn?.links || ws.flows != drawn?.flows || ws.version.id != drawn?.version.id {
      let before = cam.flatMap { _ in selectedNode }
      map = MapLayout(ws)
      drawn = ws
      if let a = before, let b = selectedNode, let c = cam { cam = Camera(s: c.s, x: c.x + (a.midX - b.midX) * c.s, y: c.y + (a.midY - b.midY) * c.s) }
    }
    if cam == nil {
      if let m = stage.review.mapCamera { cam = centred(CGPoint(x: m.x, y: m.y), m.scale) } else { (cam, placed) = (opening, .opening) }
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let on = stage.review.onMap
    guard let ws = stage.review.ws, viewport.width > 40, on || !isHidden else { return }
    adopt()
    guard let v = cam else { return }
    atOnce { draw(ws, v) }
  }

  private var usedLabels: Set<String> = [], usedDots: Set<String> = []

  private func draw(_ ws: Workspace, _ v: Camera) {
    for w in [thumbs, over, grid] { w.frame = bounds }
    veil.frame = CGRect(x: 0, y: 0, width: bounds.width, height: viewport.minY)
    let desk = Tokens.desk.ui.resolvedColor(with: traitCollection)
    veil.colors = [desk, desk, desk.withAlphaComponent(0)].map(\.cgColor)
    grid.show(v)
    (usedLabels, usedDots) = ([], [])
    let roomy = v.s >= MapView.near, area = bounds.insetBy(dx: -bounds.width / 2, dy: -bounds.height / 2)
    let byId = Dictionary(uniqueKeysWithValues: ws.screens.map { ($0.id, $0) })
    let noted = Dictionary(grouping: ws.notes.filter { $0.status != .closed && !$0.isEmpty }) { $0.screenId ?? $0.flowId ?? $0.linkId ?? "" }
    func pending(_ n: [Note]) -> Bool { n.contains { $0.status == .resolved } }
    var keep: Set<String> = [], keepShapes: Set<String> = [], number = 0, found: [UIAccessibilityElement] = []
    func element(_ r: CGRect, _ label: String, _ traits: UIAccessibilityTraits, _ run: @escaping () -> Void, _ actions: [UIAccessibilityCustomAction] = []) {
      let e = Tappable(accessibilityContainer: self)
      (e.accessibilityFrameInContainerSpace, e.accessibilityLabel, e.accessibilityTraits, e.run, e.accessibilityCustomActions) = (r, label, traits, run, actions)
      found.append(e)
    }

    var lastY = -CGFloat.infinity
    for h in map.headings where !h.name.isEmpty {
      let y = roomy ? v.at(h.at).y : v.at(CGPoint(x: 0, y: h.middle)).y, x = v.at(CGPoint(x: map.bounds.minX, y: 0)).x
      if !roomy, y - lastY < 18 { continue }  // the rows are closer together than the names are tall
      lastY = y
      let mine = h.id.flatMap { noted[$0] }
      let l = label("h\(h.id ?? "")", h.name, roomy ? Tokens.title : Tokens.caption, roomy ? Tokens.ink : Tokens.subtle, cut: .byTruncatingMiddle)
      let w = min(l.intrinsicContentSize.width + 1, roomy ? 300 : 128)
      l.textAlignment = roomy ? .left : .right
      l.frame = roomy ? CGRect(x: v.at(h.at).x, y: y, width: w, height: 22) : CGRect(x: x - 20 - w, y: y - 9, width: w, height: 18)
      if let mine { dot("h\(h.id!)", CGPoint(x: roomy ? l.frame.maxX + 9 : l.frame.minX - 9, y: l.frame.midY), pending(mine)) }
      if let id = h.id {
        element(l.frame.insetBy(dx: -8, dy: -11), "Flow, \(h.name)\(mine.map { ", \(Say.count($0.count, "note"))" } ?? "")", [.button], { [weak self] in self?.open(.flow(id)) }, [UIAccessibilityCustomAction(name: "Add flow note") { [stage] _ in stage.addNote(flow: id); return true }])
      }
    }

    outline.isHidden = true
    for id in map.order {
      guard let s = byId[id], let node = map.nodes[id] else { continue }
      if s.kind == .screen, !s.captures.isEmpty { number += 1 }
      let r = v.at(node), mine = noted[id], selected = id == stage.review.screenId
      guard area.intersects(r) else { continue }
      if s.kind == .screen, let c = s.latest {
        let p = pages[c.id] ?? Page(c)
        if p.superview == nil { thumbs.addSubview(p); pages[c.id] = p }
        let long = MapLayout.isLong(c)
        let level: ImageStore.Level = max(r.width, long ? 0 : r.height) * traitCollection.displayScale > 900 ? .full : .small
        let img = stage.images.image(c, level)
        if img == nil, stage.images.isWithheld(c, width: level == .small || c.kind == .video ? Files.small : nil) {
          p.clear()
        } else {
          p.show(img)
        }
        p.place(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.width / CGFloat(c.aspect)), clip: r, shadow: true)
        keep.insert(c.id)
      } else {
        let l = shapes[id] ?? CAShapeLayer()
        if l.superlayer == nil { thumbs.layer.addSublayer(l); shapes[id] = l }
        l.path = MapView.outline(of: s, r)
        (l.fillColor, l.strokeColor, l.lineWidth) = (Tokens.surface.ui.resolvedColor(with: traitCollection).cgColor, Tokens.muted.ui.resolvedColor(with: traitCollection).cgColor, 1)
        keepShapes.insert(id)
        if roomy || s.kind == .screen {
          let t = label("n\(id)", s.kind == .screen && !roomy ? "" : s.title, Tokens.caption, s.kind == .screen ? Tokens.subtle : Tokens.ink, lines: 3)
          t.textAlignment = .center
          t.frame = r.insetBy(dx: s.kind == .decision ? r.width * 0.14 : 8, dy: 4)
        }
      }
      if s.kind == .screen {
        let caption = CGRect(x: r.minX, y: r.maxY, width: 210, height: 30)
        if roomy || selected && !map.nodes.contains(where: { $0.key != id && v.at($0.value).intersects(caption) }) {
          let line = NSMutableAttributedString(string: number > 0 && !s.captures.isEmpty ? "\(number)  " : "", attributes: [.font: Tokens.counter.ui, .foregroundColor: Tokens.subtle.ui])
          if s.latest?.kind == .video { line.append(NSAttributedString(string: "\u{25B6}\u{FE0E}  ", attributes: [.font: Tokens.caption.ui, .foregroundColor: Tokens.subtle.ui])) }
          line.append(NSAttributedString(string: roomy ? s.title : s.fullTitle, attributes: [.font: Tokens.label.ui, .foregroundColor: Tokens.ink.ui]))
          let t = label("t\(id)", nil, Tokens.label, Tokens.ink)
          if t.attributedText != line { t.attributedText = line }
          let room = roomy ? max(60, min(220, (map.room[id] ?? 400) * v.s - 24)) : min(200, ceil(t.intrinsicContentSize.width))
          // At the right edge a long name moves to the left, until it ends where the screen ends.
          let x = roomy ? r.minX : max(min(r.minX, viewport.maxX - 12 - room), min(r.minX, r.maxX - room))
          t.frame = CGRect(x: x, y: r.maxY + 8, width: room, height: 18)
          let second = [s.state, s.latest.map(MapLayout.isLong) == true ? "Long page" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
          if roomy, !second.isEmpty { label("g\(id)", second, Tokens.caption, Tokens.subtle).frame = CGRect(x: r.minX, y: r.maxY + 26, width: room, height: 18) }
        }
      }
      if let mine { dot(id, CGPoint(x: r.maxX, y: r.minY), pending(mine)) }
      if selected {
        outline.isHidden = false
        outline.strokeColor = Tokens.accent.ui.resolvedColor(with: traitCollection).cgColor
        outline.path = CGPath(rect: r.insetBy(dx: -5, dy: -5), transform: nil)
      }
      if bounds.intersects(r) {
        let word = s.kind == .screen ? "screen \(number), \(s.verdict.title)" : s.kind == .step ? "step" : "decision"
        element(r, "\(s.fullTitle), \(word)\(mine.map { ", \(Say.count($0.count, "note"))" } ?? "")", selected ? [.button, .selected] : [.button], { [weak self] in self?.openNode(id) })
      }
    }
    for (id, p) in pages where !keep.contains(id) { p.removeFromSuperview(); pages[id] = nil }
    for (id, l) in shapes where !keepShapes.contains(id) { l.removeFromSuperlayer(); shapes[id] = nil }

    let lines = CGMutablePath(), tips = CGMutablePath(), hot = CGMutablePath(), chosen = stage.review.note(stage.review.selected)?.linkId
    var t = CGAffineTransform(a: v.s, b: 0, c: 0, d: v.s, tx: v.x, ty: v.y)
    for w in map.wires {
      guard let p = w.path.copy(using: &t), area.intersects(p.boundingBox.insetBy(dx: -2, dy: -2)) else { continue }
      lines.addPath(p)
      if w.id == chosen { hot.addPath(p) }
      let e = v.at(w.end), k = min(7, max(4, 9 * v.s))
      tips.move(to: CGPoint(x: e.x + cos(w.angle) * k, y: e.y + sin(w.angle) * k))
      for side in [CGFloat(2.4), -2.4] { tips.addLine(to: CGPoint(x: e.x + cos(w.angle + side) * k * 0.9, y: e.y + sin(w.angle + side) * k * 0.9)) }
      tips.closeSubpath()
      let at = v.at(w.labelAt)
      var frame = CGRect(x: at.x - 22, y: at.y - 22, width: 44, height: 44)
      if roomy, !w.label.isEmpty {
        let l = label("w\(w.id)", w.label, Tokens.caption, Tokens.subtle, back: true), width = min(max(60, w.labelRoom * v.s), l.intrinsicContentSize.width + 6)
        l.textAlignment = .center
        l.frame = CGRect(x: at.x - width / 2, y: at.y - 9, width: width, height: 18)
        frame = l.frame
      }
      if let mine = noted[w.id] { dot("w\(w.id)", CGPoint(x: frame.maxX + (w.label.isEmpty || !roomy ? -22 : 7), y: at.y), pending(mine)) }
      if roomy, bounds.intersects(frame), let link = ws.links.first(where: { $0.id == w.id }) {
        let ends = "\(byId[w.from]?.fullTitle ?? "") to \(byId[w.to]?.fullTitle ?? "")", id = w.id
        element(frame, "Link\(link.label.isEmpty ? "" : ", \(link.label)"), \(ends)", [.button], { [weak self] in self?.open(.link(id)) }, [UIAccessibilityCustomAction(name: "Add link note") { [stage] _ in stage.addNote(link: id); return true }])
      }
    }
    (wires.path, heads.path, hotWire.path) = (lines, tips, hot)
    wires.strokeColor = Tokens.muted.ui.resolvedColor(with: traitCollection).cgColor
    heads.fillColor = Tokens.muted.ui.resolvedColor(with: traitCollection).cgColor
    hotWire.strokeColor = Tokens.accent.ui.resolvedColor(with: traitCollection).cgColor

    for (k, l) in labels where !usedLabels.contains(k) { l.removeFromSuperview(); labels[k] = nil }
    for (k, d) in dots where !usedDots.contains(k) { d.removeFromSuperlayer(); dots[k] = nil }
    elements = found
  }

  private static func outline(of s: Screen, _ r: CGRect) -> CGPath {
    guard s.kind == .decision else { return CGPath(roundedRect: r, cornerWidth: s.kind == .step ? min(12, r.height / 2) : 0, cornerHeight: s.kind == .step ? min(12, r.height / 2) : 0, transform: nil) }
    let p = CGMutablePath(), k = r.width * 0.14
    p.addLines(between: [CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.minX + k, y: r.minY), CGPoint(x: r.maxX - k, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX - k, y: r.maxY), CGPoint(x: r.minX + k, y: r.maxY)])
    p.closeSubpath()
    return p
  }

  private func label(_ key: String, _ text: String?, _ face: Tokens.Face, _ colour: Tokens.Swatch, cut: NSLineBreakMode = .byTruncatingMiddle, lines: Int = 1, back: Bool = false) -> UILabel {
    let l = labels[key] ?? UILabel()
    if l.superview == nil { over.addSubview(l); labels[key] = l }
    if let text, l.text != text { l.text = text }
    if text != nil { (l.font, l.textColor) = (face.ui, colour.ui) }
    (l.lineBreakMode, l.numberOfLines) = (cut, lines)
    l.backgroundColor = back ? Tokens.desk.ui : .clear
    l.isAccessibilityElement = false
    usedLabels.insert(key)
    return l
  }
  private func dot(_ key: String, _ p: CGPoint, _ pending: Bool) {
    let d = dots[key] ?? CALayer()
    if d.superlayer == nil { over.layer.addSublayer(d); dots[key] = d }
    d.frame = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
    d.cornerRadius = 4.5
    d.borderWidth = 1.5
    d.borderColor = Tokens.desk.ui.resolvedColor(with: traitCollection).cgColor
    d.backgroundColor = (pending ? Tokens.pending : Tokens.accent).ui.resolvedColor(with: traitCollection).cgColor
    usedDots.insert(key)
  }

  // MARK: touches

  private var finger = CGPoint.zero
  override func began(at p: CGPoint, toward d: CGPoint) { finger = p }
  override func moved(to p: CGPoint, touch: UITouch, event: UIEvent?) {
    pan(CGPoint(x: p.x - finger.x, y: p.y - finger.y))
    finger = p
  }
  override func ended(at p: CGPoint, speed: CGPoint) {
    remember()
    coast(speed) { [weak self] in self?.pan($0) ?? false }
  }
  @discardableResult private func pan(_ d: CGPoint) -> Bool {
    guard let c = cam else { return false }
    let to = clamped(Camera(s: c.s, x: c.x + d.x, y: c.y + d.y))
    (cam, placed) = (to, nil)
    setNeedsLayout()
    return to != c
  }
  override func zoomed(by k: CGFloat, from a: CGPoint, to b: CGPoint) {
    guard let c = cam else { return }
    let s = min(max(c.s * k, min(fitted.s, 0.1)), 8), z = s / c.s
    placed = nil
    cam = clamped(Camera(s: s, x: b.x - (a.x - c.x) * z, y: b.y - (a.y - c.y) * z))
    setNeedsLayout()
  }
  override func zoomEnded() { remember() }
  override func doubleTapped(at p: CGPoint) { fitWhole() }

  private func openNode(_ id: String) {
    guard let s = stage.review.ws?.screen(id) else { return }
    if s.kind == .screen, !s.captures.isEmpty { stage.go(to: id) } else { open(.node(id)) }
  }
  private func open(_ scope: Scope) {
    let mine = stage.review.ws.map { $0.notes(for: .all).filter { scope.holds($0) } } ?? []
    if !mine.isEmpty { (stage.halfSheet, stage.sheet) = (false, .notes(scope: scope)); return }
    switch scope {
    case .flow(let id): stage.addNote(flow: id)
    case .link(let id): stage.addNote(link: id)
    case .node(let id), .screen(let id): stage.addNote(node: id)
    }
  }

  override func tapped(at p: CGPoint) {
    guard let v = cam, stage.review.writing == nil else { return }
    func wide(_ r: CGRect) -> CGRect { r.insetBy(dx: min(0, (r.width - 44) / 2), dy: min(0, (r.height - 44) / 2)) }
    let nodes = map.nodes.map { ($0.key, v.at($0.value)) }
    if let hit = nodes.first(where: { n in n.1.contains(p) || labels["t\(n.0)"]?.frame.insetBy(dx: 0, dy: -6).contains(p) == true }) { return openNode(hit.0) }
    if let h = map.headings.first(where: { h in h.id.flatMap { labels["h\($0)"] }.map { wide($0.frame).contains(p) } ?? false }), let id = h.id { return open(.flow(id)) }
    if let near = nodes.filter({ wide($0.1).contains(p) }).min(by: { CGPoint(x: $0.1.midX, y: $0.1.midY).distance(p) < CGPoint(x: $1.1.midX, y: $1.1.midY).distance(p) }) { return openNode(near.0) }
    var t = CGAffineTransform(a: v.s, b: 0, c: 0, d: v.s, tx: v.x, ty: v.y)
    let w = map.wires.compactMap { w -> (String, CGFloat)? in
      if labels["w\(w.id)"]?.frame.insetBy(dx: -4, dy: -13).contains(p) == true { return (w.id, 0) }
      guard let q = w.path.copy(using: &t) else { return nil }
      return [8, 20, 32, 44].first { q.copy(strokingWithWidth: $0, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p) }.map { (w.id, $0) }
    }.min { $0.1 < $1.1 }
    if let w { open(.link(w.0)) }
  }

  override var accessibilityElements: [Any]? { get { elements } set {} }

  /// Clears cached thumbnails on pages whose local files were removed.
  func clearPages(for keys: Set<String>) {
    for p in pages.values {
      let fk = Files.key(p.capture.media, nil), sk = Files.key(p.capture.media, Files.small)
      if keys.isEmpty || keys.contains(sk) || keys.contains(fk) { p.clear() }
    }
    setNeedsLayout()
  }
}

extension Scope {
  func holds(_ n: Note) -> Bool {
    switch self {
    case .flow(let id): n.flowId == id
    case .link(let id): n.linkId == id
    case .screen(let id), .node(let id): n.screenId == id
    }
  }
}

private final class Tappable: UIAccessibilityElement {
  var run: () -> Void = {}
  override func accessibilityActivate() -> Bool { run(); return true }
}

/// Dots that move with the map, never closer than 8 points.
@MainActor private final class Grid: UIView {
  private let dots = CAReplicatorLayer(), row = CAReplicatorLayer(), dot = CALayer()
  init() {
    super.init(frame: .zero)
    row.addSublayer(dot)
    dots.addSublayer(row)
    layer.addSublayer(dots)
    recolour()
    // By itself, as the traits of a view above it change earlier than its own.
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (g: Grid, _) in g.recolour() }
  }
  required init?(coder: NSCoder) { fatalError() }
  private func recolour() { dot.backgroundColor = Tokens.dot.ui.resolvedColor(with: traitCollection).cgColor }
  func show(_ v: MapView.Camera) {
    var pitch = 20 * v.s
    while pitch < 8 { pitch *= 2 }
    while pitch > 40 { pitch /= 2 }
    func first(_ o: CGFloat) -> CGFloat { o.truncatingRemainder(dividingBy: pitch) - pitch }
    dot.frame = CGRect(x: 0, y: 0, width: 1.7, height: 1.7)
    dot.cornerRadius = 0.85
    row.instanceCount = Int(bounds.width / pitch) + 3
    row.instanceTransform = CATransform3DMakeTranslation(pitch, 0, 0)
    dots.instanceCount = Int(bounds.height / pitch) + 3
    dots.instanceTransform = CATransform3DMakeTranslation(0, pitch, 0)
    dots.frame = CGRect(x: first(v.x), y: first(v.y), width: 0, height: 0)
  }
}
