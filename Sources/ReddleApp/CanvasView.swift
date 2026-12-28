import AVFoundation
import AppKit
import ReddleCore
import SwiftUI

/// Draws captures, the map and marks, and turns mouse, trackpad and keys into review actions.
/// Screen and Map share this one view. A flight moves the selected capture from one to the other.
@MainActor final class CanvasView: NSView {
  let model: AppModel
  let images = ImageStore()

  // Layers, back to front
  private let dots = CALayer()
  private let wires = CAShapeLayer(), arrowheads = CAShapeLayer(), wireHot = CAShapeLayer()
  private let words = CALayer(), shapes = CALayer()
  private let stage = CALayer(), media = CALayer()
  private let outline = CAShapeLayer()
  private let inkEdge = CAShapeLayer(), inkWhite = CAShapeLayer(), ink = CAShapeLayer(), inkHot = CAShapeLayer()
  private let leadEdge = CAShapeLayer(), lead = CAShapeLayer()
  private let pins = CALayer()
  /// Shows for a moment while a long page scrolls.
  private let scroller = CALayer()
  private var scrollerFade: Task<Void, Never>?
  private var mediaLayers: [String: MediaLayer] = [:]
  private var drawLayers: [String: DrawLayer] = [:]
  private var used: Set<String> = []

  // Map camera
  struct Camera { var c = CGPoint.zero; var s: CGFloat = 1 }
  private(set) var cam = Camera()
  private var layoutQueued = false
  private var savedCams: [String: Camera] = [:]
  private var camVersion: String?
  /// Until the reviewer has seen this map, its opening position follows the window and the selected screen.
  private var mapSeen = false
  /// The whole map is on show, so keep it that way when the window changes size.
  private var camFitted = false
  private(set) var map = MapLayout(nil)

  // Screen view: zoom as a multiple of the fitted size, centre as fractions of the capture
  struct Look { var zoom: CGFloat = 1; var cx: CGFloat = 0.5; var cy: CGFloat = 0.5; var fitted = true; var wide = false }
  private var look = Look()
  private var savedLooks: [String: Look] = [:]
  private var paneIds: [String] = []

  // Motion
  private var link: CADisplayLink?
  private var motion: (start: CFTimeInterval, spec: Tokens.Motion, step: (CGFloat) -> Void, end: () -> Void)?
  /// 0 is Map, 1 is Screen.
  private var focus: CGFloat = 1
  private var ghost: (panes: [(Capture, CGRect)], t: CGFloat, dir: CGFloat)?
  private var momentumLock = false

  // On show right now, front to back
  struct Placed { var capture: Capture; var screenId: String; var rect: CGRect; var clip: CGRect; var inMap: Bool }
  private(set) var placed: [Placed] = []
  private(set) var pinRects: [(note: String, rect: CGRect)] = []

  // Pointer
  private enum Drag {
    case none, pan(last: CGPoint, moved: Bool, hit: Placed?)
    case draw(on: Placed, points: [CGPoint], time: Double?)
    case move(note: String, index: Int, from: CGPoint, on: Placed, original: Mark, moved: Bool)
  }
  private var drag = Drag.none
  private var draftMark: (Mark, CGRect)?
  private var spaceDown = false, spaceUsed = false
  private var selectedMark: (note: String, index: Int)?
  private var hoverWire: String?
  private var pendingPin: Task<Void, Never>?
  private var editorHost: NSHostingView<NoteEditor>?
  private var lastSize = CGSize.zero

  init(model: AppModel) {
    self.model = model
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    let root = layer!
    stage.masksToBounds = true
    for l in [dots, wires, arrowheads, wireHot, shapes, words, stage] as [CALayer] { root.addSublayer(l) }
    for l in [media, outline, inkEdge, inkWhite, ink, inkHot, leadEdge, lead, pins, scroller] as [CALayer] { stage.addSublayer(l) }
    for l in [wires, wireHot, outline, inkEdge, inkWhite, ink, inkHot, leadEdge, lead] { l.fillColor = nil; l.lineCap = .round; l.lineJoin = .round }
    inkEdge.lineWidth = 7
    inkWhite.lineWidth = 5
    ink.lineWidth = 2.5
    inkHot.lineWidth = 1.5
    inkHot.lineDashPattern = [4, 4]
    outline.lineWidth = 2
    leadEdge.lineWidth = 3
    lead.lineWidth = 1
    scroller.cornerRadius = 3
    scroller.opacity = 0
    wires.lineWidth = 1.5
    wireHot.lineWidth = 2.5
    images.onLoad = { [weak self] in self?.layoutSoon() }
    model.canvas = self
    model.playback.onTick = { [weak self] in self?.layoutScene() }
    let host = NSHostingView(rootView: NoteEditor(model: model))
    host.isHidden = true
    host.sizingOptions = [.intrinsicContentSize]
    addSubview(host)
    editorHost = host
    recolour()
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Review canvas")
  }
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override var focusRingType: NSFocusRingType { get { .none } set {} }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); recolour(); layoutScene() }
  override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); drawLayers.values.forEach { $0.key = "" }; recolour(); layoutScene() }
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); takeFocus() }

  override func setFrameSize(_ s: NSSize) {
    if s == lastSize { return super.setFrameSize(s) }
    let first = lastSize == .zero
    lastSize = s
    if first {
      super.setFrameSize(s)
      startCamera()
      return layoutScene()
    }
    // Stay at the same place on a long page, and keep the selected mark where it was on screen.
    let at = scrolled(), mark = selectedMarkY()
    super.setFrameSize(s)
    if !mapSeen, model.mode == .screen { startMapCamera() } else if camFitted { cam = fitCam() }
    if model.mode == .screen, look.fitted { look = fitLook(wide: look.wide) }
    if let at { scroll(to: at) }
    if let mark, let now = selectedMarkY(anywhere: true), let r = paneRects(look).first?.1 { look.cy += (now - mark) / r.height }
    clampLook()
    layoutScene()
  }

  /// How far down a page you are: 0 at the top, 1 at the end, nil when all of it shows.
  private func scrolled() -> CGFloat? {
    let v = viewport
    guard model.mode == .screen, let r = paneRects(look).first?.1, r.height > v.height + 1 else { return nil }
    return (v.minY - r.minY) / (r.height - v.height)
  }
  private func scroll(to f: CGFloat) {
    let v = viewport
    guard let r = paneRects(look).first?.1, r.height > v.height + 1 else { return }
    let y = clampRange(r.height, v.height)
    look.cy = y.lowerBound + (y.upperBound - y.lowerBound) * min(max(f, 0), 1)
  }
  private func selectedMarkY(anywhere: Bool = false) -> CGFloat? {
    guard model.mode == .screen, let n = model.note(model.selectedNoteId), let b = n.marks.first?.bounds, let r = paneRects(look).first(where: { $0.0.id == n.captureId })?.1 else { return nil }
    let y = r.minY + b.y * r.height
    return anywhere || (0...bounds.height).contains(y) ? y : nil
  }

  private func flashScroller() {
    guard scrolled() != nil else { return }
    scrollerFade?.cancel()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    scroller.opacity = 0.7
    CATransaction.commit()
    scrollerFade = Task { [weak self] in
      try? await Task.sleep(for: .seconds(0.9))
      if !Task.isCancelled { self?.scroller.opacity = 0 }
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }

  private var dark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
  private func cg(_ s: Tokens.Swatch) -> CGColor {
    var c = CGColor.black
    effectiveAppearance.performAsCurrentDrawingAppearance { c = s.ns.cgColor }
    return c
  }

  private func recolour() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.backgroundColor = cg(Tokens.desk)
    wires.strokeColor = cg(Tokens.muted)
    arrowheads.fillColor = cg(Tokens.muted)
    wireHot.strokeColor = cg(Tokens.accent)
    outline.strokeColor = cg(Tokens.accent)
    inkEdge.strokeColor = cg(Tokens.edge)
    inkWhite.strokeColor = cg(Tokens.halo)
    ink.strokeColor = cg(Tokens.mark)
    inkHot.strokeColor = cg(Tokens.focus)
    leadEdge.strokeColor = cg(Tokens.halo)
    lead.strokeColor = CGColor(srgbRed: 0.08, green: 0.1, blue: 0.12, alpha: 1)
    scroller.backgroundColor = cg(Tokens.muted)
    let dot = cg(Tokens.dot)
    let tile = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
      NSColor(cgColor: dot)!.setFill()
      NSBezierPath(ovalIn: NSRect(x: 9.15, y: 9.15, width: 1.7, height: 1.7)).fill()
      return true
    }
    dots.backgroundColor = NSColor(patternImage: tile).cgColor
    CATransaction.commit()
  }

  // MARK: - Geometry

  private var viewport: CGRect {
    let two = model.panes.count > 1, video = model.panes.contains { $0.kind == .video }
    let top: CGFloat = two ? 72 : 52, bottom: CGFloat = video ? 130 : 86
    return CGRect(x: 72, y: top, width: max(100, bounds.width - 144), height: max(100, bounds.height - top - bottom))
  }
  private var mapViewport: CGRect { CGRect(x: 86, y: 24, width: max(100, bounds.width - 124), height: max(100, bounds.height - 88)) }

  private func paneViewports(_ n: Int) -> [CGRect] {
    let v = viewport
    if n < 2 { return [v] }
    let w = (v.width - 24) / 2
    return [CGRect(x: v.minX, y: v.minY, width: w, height: v.height), CGRect(x: v.maxX - w, y: v.minY, width: w, height: v.height)]
  }

  private func fitWidth(_ c: Capture, _ v: CGRect) -> CGFloat { min(v.width, v.height * CGFloat(c.aspect)) }

  /// The width a long page reads well at: the window, but never blown up past its real size.
  private func readingWidth(_ c: Capture, _ v: CGRect) -> CGFloat {
    let phone = c.width < 1400 && MapLayout.isLong(c) && ["phone", "android", "pixel", "galaxy", "ios"].contains { (model.screen?.device ?? "").lowercased().contains($0) }
    return min(v.width, phone ? 430 : CGFloat(c.width))
  }
  private func startsLong(_ c: Capture, _ v: CGRect) -> Bool {
    MapLayout.isLong(c) && readingWidth(c, v) / CGFloat(c.aspect) > 1.5 * v.height
  }

  /// The look a capture opens with.
  private func fitLook(wide: Bool) -> Look {
    let ps = model.panes
    guard let c = ps.first else { return Look() }
    let v = paneViewports(ps.count)[0]
    if wide { return Look(zoom: readingWidth(c, v) / fitWidth(c, v), cx: 0.5, cy: 0, fitted: true, wide: true) }
    return Look()
  }
  private func openingLook() -> Look {
    let ps = model.panes
    guard let c = ps.last else { return Look() }
    return fitLook(wide: startsLong(c, paneViewports(ps.count).last!))
  }

  private func clampRange(_ size: CGFloat, _ room: CGFloat) -> ClosedRange<CGFloat> {
    if size <= room + 0.5 { return 0.5...0.5 }
    let m = room / 2 / size
    return m...(1 - m)
  }

  /// Where each pane's capture sits. Long pages that differ in height scroll together, top to top and end to end.
  private func paneRects(_ look: Look) -> [(Capture, CGRect)] {
    let ps = model.panes, vs = paneViewports(ps.count)
    guard let lead = ps.first else { return [] }
    let leadW = fitWidth(lead, vs[0]) * look.zoom
    let rx = clampRange(leadW, vs[0].width), ry = clampRange(leadW / CGFloat(lead.aspect), vs[0].height)
    func part(_ v: CGFloat, _ r: ClosedRange<CGFloat>) -> CGFloat { r.upperBound > r.lowerBound ? (min(max(v, r.lowerBound), r.upperBound) - r.lowerBound) / (r.upperBound - r.lowerBound) : 0 }
    let fx = part(look.cx, rx), fy = part(look.cy, ry)
    return zip(ps, vs).enumerated().map { i, pair in
      let (c, v) = pair
      let w = fitWidth(c, v) * look.zoom, h = w / CGFloat(c.aspect)
      let cx = clampRange(w, v.width), cy = clampRange(h, v.height)
      let x = cx.lowerBound + (cx.upperBound - cx.lowerBound) * fx, y = cy.lowerBound + (cy.upperBound - cy.lowerBound) * fy
      var r = CGRect(x: v.midX - x * w, y: v.midY - y * h, width: w, height: h)
      // Narrow captures sit next to each other in the middle, so the eye travels less.
      if ps.count == 2, w < v.width { r.origin.x = i == 0 ? v.maxX - w : v.minX }
      return (c, r)
    }
  }

  private func clampLook() {
    guard let c = model.panes.first else { return }
    let v = paneViewports(model.panes.count)[0], w = fitWidth(c, v) * look.zoom
    let rx = clampRange(w, v.width), ry = clampRange(w / CGFloat(c.aspect), v.height)
    look.cx = min(max(look.cx, rx.lowerBound), rx.upperBound)
    look.cy = min(max(look.cy, ry.lowerBound), ry.upperBound)
  }

  func project(_ p: CGPoint, _ cam: Camera) -> CGPoint {
    let v = mapViewport
    return CGPoint(x: v.midX + (p.x - cam.c.x) * cam.s, y: v.midY + (p.y - cam.c.y) * cam.s)
  }
  func project(_ r: CGRect, _ cam: Camera) -> CGRect {
    CGRect(origin: project(r.origin, cam), size: CGSize(width: r.width * cam.s, height: r.height * cam.s))
  }
  private func unproject(_ p: CGPoint) -> CGPoint {
    let v = mapViewport
    return CGPoint(x: cam.c.x + (p.x - v.midX) / cam.s, y: cam.c.y + (p.y - v.midY) / cam.s)
  }

  private func fitCam() -> Camera {
    let v = mapViewport, b = map.bounds
    let s = min(1.2, v.width / b.width, v.height / b.height)
    if s >= CanvasView.near || map.headings.isEmpty { return Camera(c: CGPoint(x: b.midX, y: b.midY), s: s) }
    // From far away the flow names stand in a column of their own on the left.
    let t = min((v.width - 148) / b.width, v.height / b.height)
    return Camera(c: CGPoint(x: b.midX - 74 / t, y: b.midY), s: t)
  }
  /// Closer than this the map shows captions and arrow labels.
  static let near: CGFloat = 0.55

  private func headingFrame(_ h: MapLayout.Heading, _ v: Camera) -> CGRect {
    if v.s < CanvasView.near {
      let p = project(CGPoint(x: h.at.x, y: h.middle), v), w = min(128, NSAttributedString(h.name, Tokens.caption, .black).size().width.rounded(.up) + 2)
      return CGRect(x: p.x - 20 - w, y: p.y - 7, width: w, height: 14)
    }
    let p = project(h.at, v)
    return CGRect(x: p.x, y: min(p.y, project(CGPoint(x: 0, y: h.top), v).y - 26), width: min(max(120, 420 * v.s), NSAttributedString(h.name, Tokens.title, .black).size().width.rounded(.up) + 2), height: 20)
  }

  private func clampCam() {
    let fit = fitCam().s
    cam.s = min(max(cam.s, min(fit, 0.1)), 8)
    // Keep a little of the map in reach at every edge.
    let v = mapViewport, b = map.bounds, k = 48 / cam.s
    cam.c.x = min(max(cam.c.x, b.minX + k - v.width / 2 / cam.s), b.maxX - k + v.width / 2 / cam.s)
    cam.c.y = min(max(cam.c.y, b.minY + k - v.height / 2 / cam.s), b.maxY - k + v.height / 2 / cam.s)
  }

  private func startCamera() {
    if mapSeen, let id = camVersion { savedCams[id] = cam }
    camVersion = model.ws?.version.id
    startMapCamera()
    look = openingLook()
    focus = model.mode == .screen ? 1 : 0
    if focus == 0 { mapSeen = true }
  }

  private func startMapCamera() {
    mapSeen = false
    camFitted = false
    if let id = camVersion, let c = savedCams[id] { cam = c; mapSeen = true } else {
      let fit = fitCam()
      if fit.s >= CanvasView.near { cam = fit; camFitted = true } else {
        cam = Camera(c: map.nodes[model.screenId ?? ""].map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: map.bounds.minX, y: map.bounds.minY), s: 0.75)
        // Start at the edge of the graph instead of showing empty desk beside it.
        let v = mapViewport, b = map.bounds
        let hw = v.width / 2 / cam.s, hh = v.height / 2 / cam.s
        cam.c.x = b.width < hw * 2 ? b.midX : min(max(cam.c.x, b.minX + hw), b.maxX - hw)
        cam.c.y = b.height < hh * 2 ? b.midY : min(max(cam.c.y, b.minY + hh), b.maxY - hh)
      }
    }
  }

  // MARK: - Model changes

  /// The data changed. `fresh` means a different version is on show.
  func reload(fresh: Bool = false) {
    let before = model.screenId.flatMap { map.nodes[$0] }
    map = MapLayout(model.ws)
    if fresh {
      stopMotion()
      savedLooks = [:]
      paneIds = []
      selectedMark = nil
      startCamera()
    } else if let before, let after = model.screenId.flatMap({ map.nodes[$0] }) {
      // Keep the selected screen where it was on the window.
      cam.c.x += after.midX - before.midX
      cam.c.y += after.midY - before.midY
    }
    panesChanged()
  }

  /// Several captures often finish loading together. Lay out once for all of them.
  private func layoutSoon() {
    guard !layoutQueued else { return }
    layoutQueued = true
    DispatchQueue.main.async { [weak self] in
      self?.layoutQueued = false
      self?.layoutScene()
    }
  }

  private func rememberLook() { if !paneIds.isEmpty { savedLooks[paneIds.joined(separator: "+")] = look } }

  private func adoptPanes() {
    let ids = model.panes.map(\.id)
    if ids != paneIds {
      rememberLook()
      paneIds = ids
      if !ids.isEmpty { look = savedLooks[ids.joined(separator: "+")] ?? openingLook() }
      model.playback.load(model.panes)
    }
    if look.fitted { look = look.wide ? { var l = fitLook(wide: true); l.cy = look.cy; return l }() : Look() }
    clampLook()
  }

  func panesChanged() {
    let was = focus == 1 ? paneRects(look) : []
    let old = paneIds
    adoptPanes()
    if focus == 1, old != paneIds, !old.isEmpty, !paneIds.isEmpty, Set(old).intersection(paneIds).isEmpty == false, !reduceMotion {
      // Compare opens or closes: slide the shared capture to its new place.
      let from = Dictionary(uniqueKeysWithValues: was.map { ($0.0.id, $0.1) })
      paneFrom = from
      run(Tokens.step) { [weak self] t in self?.paneT = t } end: { [weak self] in self?.paneFrom = [:]; self?.paneT = 1 }
    }
    layoutScene()
  }
  private var paneFrom: [String: CGRect] = [:]
  private var paneT: CGFloat = 1

  func screenChanged(forward: Bool, animated: Bool) {
    let old = paneRects(look).isEmpty ? [] : lastPanes
    adoptPanes()
    selectedMark = nil
    momentumLock = true
    if animated, !reduceMotion, !old.isEmpty {
      ghost = (old, 0, forward ? 1 : -1)
      run(Tokens.step) { [weak self] t in self?.ghost?.t = t } end: { [weak self] in self?.ghost = nil }
    } else {
      ghost = nil
    }
    layoutScene()
    preload()
  }
  private var lastPanes: [(Capture, CGRect)] = []

  private func preload() {
    guard let i = model.index else { return }
    for j in [i + 1, i - 1, i + 2] where model.reviewable.indices.contains(j) { if let c = model.reviewable[j].latest, c.kind == .image { _ = images.image(c, .full) } }
  }

  func modeChanged() {
    selectedMark = nil
    adoptPanes()
    let to: CGFloat = model.mode == .screen ? 1 : 0
    if to == 0, !mapSeen { startMapCamera(); mapSeen = true }
    if to == 0, let id = model.screenId, let r = map.nodes[id] {
      // Bring the selected screen into view without moving more than needed.
      let v = mapViewport.insetBy(dx: 40, dy: 60), w = project(r, cam)
      if w.minX < v.minX { cam.c.x -= (v.minX - w.minX) / cam.s } else if w.maxX > v.maxX { cam.c.x += min(w.maxX - v.maxX, w.minX - v.minX) / cam.s }
      if w.minY < v.minY { cam.c.y -= (v.minY - w.minY) / cam.s } else if w.maxY > v.maxY { cam.c.y += min(w.maxY - v.maxY, w.minY - v.minY) / cam.s }
    }
    if reduceMotion || bounds.width < 10 { focus = to; layoutScene(); return }
    let from = focus
    run(Tokens.flight) { [weak self] t in self?.focus = from + (to - from) * t } end: { [weak self] in self?.focus = to }
    if to == 1 { preload() }
  }

  func toolChanged() { selectedMark = nil; layoutScene(); window?.invalidateCursorRects(for: self); takeFocus() }

  func centre(on id: String) {
    guard let r = map.nodes[id] else { return }
    fly(to: Camera(c: CGPoint(x: r.midX, y: r.midY), s: max(cam.s, 0.55)))
  }
  func centre(onNote n: Note) {
    if let l = n.linkId, let w = map.wires.first(where: { $0.id == l }) { fly(to: Camera(c: w.labelAt, s: max(cam.s, 0.7))) }
    if let f = n.flowId, let h = map.headings.first(where: { $0.id == f }) { fly(to: Camera(c: CGPoint(x: h.at.x + mapViewport.width / 2 / max(cam.s, 0.7) - 60, y: h.at.y + 120), s: max(cam.s, 0.7))) }
    if let s = n.screenId { centre(on: s) }
  }

  /// Scrolls a zoomed or long capture so the marks of a note are in view.
  func reveal(marks n: Note) {
    guard model.mode == .screen, let b = n.marks.first?.bounds, let r = paneRects(look).first(where: { $0.0.id == n.captureId })?.1 else { return }
    let v = viewport.insetBy(dx: 24, dy: 24), m = CGRect(x: r.minX + b.x * r.width, y: r.minY + b.y * r.height, width: b.w * r.width, height: b.h * r.height)
    let wide = min(m.width, v.width), tall = min(m.height, v.height)
    if m.minX < v.minX - 1 || m.minX + wide > v.maxX + 1 || m.minY < v.minY - 1 || m.minY + tall > v.maxY + 1 {
      var next = look
      if r.height > viewport.height { next.cy = b.midY }
      if r.width > viewport.width { next.cx = b.midX }
      glide(to: next)
      flashScroller()
    }
  }

  func takeFocus() { if let window, window.firstResponder !== self { window.makeFirstResponder(self) } }

  func focusEditor() {
    guard let host = editorHost else { return }
    host.layoutSubtreeIfNeeded()
    DispatchQueue.main.async { [weak self] in
      guard let self, let id = self.model.editingId,
        let t = (self.model.editInPanel ? self.window?.contentView : host)?.firstDescendant(GrowingText.Field.self, where: { !$0.isHiddenOrHasHiddenAncestor }) else { return }
      (t.delegate as? GrowingText.Coordinator)?.show(self.model.draft, id: id, in: t)
      self.window?.makeFirstResponder(t)
      t.setSelectedRange(NSRange(location: t.string.utf16.count, length: 0))
    }
  }

  // MARK: - Motion

  private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  private func run(_ spec: Tokens.Motion, step: @escaping (CGFloat) -> Void, end: @escaping () -> Void) {
    stopMotion()
    motion = (CACurrentMediaTime(), spec, step, end)
    step(0)
    if link == nil {
      link = displayLink(target: self, selector: #selector(tick))
      link?.add(to: .main, forMode: .common)
    }
    link?.isPaused = false
  }

  private func stopMotion() {
    guard let m = motion else { return }
    motion = nil
    m.end()
  }

  @objc private func tick() {
    guard let m = motion else { link?.isPaused = true; return }
    let p = (CACurrentMediaTime() - m.start) / m.spec.duration
    if p >= 1 {
      motion = nil
      m.step(1)
      m.end()
      link?.isPaused = true
    } else {
      m.step(ease(CGFloat(max(0, p)), m.spec))
    }
    layoutScene()
  }

  /// Solves the timing curve for x, then reads y.
  private func ease(_ x: CGFloat, _ s: Tokens.Motion) -> CGFloat {
    func b(_ t: CGFloat, _ a: CGFloat, _ c: CGFloat) -> CGFloat { 3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * c + t * t * t }
    var lo: CGFloat = 0, hi: CGFloat = 1
    for _ in 0..<18 { let m = (lo + hi) / 2; if b(m, CGFloat(s.x1), CGFloat(s.x2)) < x { lo = m } else { hi = m } }
    return b((lo + hi) / 2, CGFloat(s.y1), CGFloat(s.y2))
  }

  private func fly(to: Camera, fitted: Bool = false) {
    camFitted = fitted
    if reduceMotion { cam = to; clampCam(); return layoutScene() }
    let from = cam
    run(Tokens.flight) { [weak self] t in
      self?.cam = Camera(
        c: CGPoint(x: from.c.x + (to.c.x - from.c.x) * t, y: from.c.y + (to.c.y - from.c.y) * t), s: exp(log(from.s) + (log(to.s) - log(from.s)) * t))
    } end: { [weak self] in self?.clampCam() }
  }

  private func glide(to: Look) {
    let from = look
    var to = to
    if reduceMotion { look = to; clampLook(); return layoutScene() }
    do { look = to; clampLook(); to = look; look = from }
    run(Tokens.step) { [weak self] t in
      var l = to
      l.zoom = exp(log(from.zoom) + (log(to.zoom) - log(from.zoom)) * t)
      l.cx = from.cx + (to.cx - from.cx) * t
      l.cy = from.cy + (to.cy - from.cy) * t
      self?.look = l
    } end: { [weak self] in self?.look = to }
  }

  // MARK: - Zoom commands

  func fit() {
    if model.mode == .map { fly(to: fitCam(), fitted: true) } else { glide(to: Look()) }
  }
  func fitWidthCommand() {
    guard model.mode == .screen else { return fit() }
    var l = fitLook(wide: true)
    if !look.fitted || look.wide { l.cy = look.cy }
    glide(to: l)
  }
  func actualSize() {
    if model.mode == .map { return fly(to: Camera(c: cam.c, s: 1)) }
    guard let c = model.panes.first else { return }
    var l = look
    (l.zoom, l.fitted) = (CGFloat(c.width) / fitWidth(c, paneViewports(model.panes.count)[0]), false)
    glide(to: l)
  }
  func zoom(by k: CGFloat, at p: CGPoint? = nil) {
    stopMotion()
    if model.mode == .map {
      let p = p ?? CGPoint(x: mapViewport.midX, y: mapViewport.midY)
      let q = unproject(p), fit = fitCam().s
      camFitted = false
      cam.s = min(max(cam.s * k, min(fit, 0.1)), 8)
      cam.c = CGPoint(x: q.x - (p.x - mapViewport.midX) / cam.s, y: q.y - (p.y - mapViewport.midY) / cam.s)
      clampCam()
    } else {
      let rects = paneRects(look)
      guard let first = rects.first else { return }
      let vs = paneViewports(rects.count)
      let i = p.flatMap { p in vs.firstIndex { $0.insetBy(dx: -12, dy: -200).contains(p) } } ?? 0
      let v = vs[i], r = rects[i].1, c = first.0, p = p ?? CGPoint(x: v.midX, y: v.midY)
      let whole = fitWidth(c, vs[0]), px = CGFloat(c.width)
      let old = look.zoom
      look.zoom = min(max(old * k, min(1, 0.1 * px / whole)), max(1, 8 * px / whole))
      let f = CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height), g = look.zoom / old
      look.cx = f.x - (p.x - v.midX) / (r.width * g)
      look.cy = f.y - (p.y - v.midY) / (r.height * g)
      look.fitted = false
      look.wide = false
      clampLook()
    }
    layoutScene()
  }

  private func pan(_ dx: CGFloat, _ dy: CGFloat) {
    if model.mode == .map {
      camFitted = false
      cam.c.x -= dx / cam.s
      cam.c.y -= dy / cam.s
      clampCam()
    } else if let r = paneRects(look).first?.1 {
      look.cx -= dx / r.width
      look.cy -= dy / r.height
      clampLook()
      if !look.wide { look.fitted = look.fitted && r.width <= viewport.width && r.height <= viewport.height }
      flashScroller()
    }
    layoutScene()
  }

  // MARK: - Drawing the scene

  private func draw(_ id: String, in parent: CALayer, frame: CGRect, key: String, alpha: CGFloat = 1, _ paint: @escaping (CGContext, CGSize) -> Void) {
    let l = drawLayers[id] ?? {
      let l = DrawLayer()
      l.contentsScale = window?.backingScaleFactor ?? 2
      drawLayers[id] = l
      return l
    }()
    if l.superlayer !== parent { parent.addSublayer(l) }
    l.contentsScale = window?.backingScaleFactor ?? 2
    l.frame = CGRect(x: frame.minX.rounded(), y: frame.minY.rounded(), width: frame.width.rounded(.up), height: frame.height.rounded(.up))
    l.opacity = Float(alpha)
    l.isHidden = false
    l.look = effectiveAppearance
    l.set("\(key)|\(Int(l.frame.width))x\(Int(l.frame.height))|\(dark)", paint)
    used.insert(id)
  }

  private func text(_ id: String, _ s: NSAttributedString, at p: CGPoint, room: CGFloat, alpha: CGFloat, back: Bool = false, front: Bool = false) {
    let size = s.size()
    let w = min(room, size.width.rounded(.up) + 2), h = size.height.rounded(.up)
    if w < 12 { return }
    let pad: CGFloat = back ? 5 : 0
    let desk = cg(Tokens.desk)
    draw(id, in: front ? pins : words, frame: CGRect(x: p.x - pad, y: p.y, width: w + pad * 2, height: h), key: s.string, alpha: alpha) { ctx, size in
      if back { ctx.setFillColor(desk); ctx.fill(CGRect(origin: .zero, size: size)) }
      s.draw(with: CGRect(x: pad, y: 0, width: size.width - pad * 2, height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
  }

  private func mediaLayer(_ c: Capture) -> MediaLayer {
    if let l = mediaLayers[c.id] { return l }
    let l = MediaLayer(c)
    l.onReady = { [weak self] in self?.layoutSoon() }
    mediaLayers[c.id] = l
    media.addSublayer(l)
    return l
  }

  func layoutScene() {
    guard bounds.width > 10 else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    used = []
    placed = []
    pinRects = []
    var shownMedia: Set<String> = []

    // A flight carries the selected screen between its place on the map and its place in Screen.
    let panes = focus > 0 ? paneRects(look) : []
    var view = cam
    var flight: CGRect?
    let node = model.screenId.flatMap { map.nodes[$0] }
    if focus > 0, focus < 1, let node {
      let c = model.screen?.latest
      let a = project(CGRect(x: node.minX, y: node.minY, width: node.width, height: c.map { node.width / CGFloat($0.aspect) } ?? node.height), cam)
      let b = paneTarget(c) ?? a
      let w = exp(log(a.width) + (log(b.width) - log(a.width)) * focus)
      let h = w * a.height / a.width
      // Follow the top centre, so long pages do not swing.
      let x = a.midX + (b.midX - a.midX) * focus, y = a.minY + (b.minY - a.minY) * focus
      let r = CGRect(x: x - w / 2, y: y, width: w, height: h)
      flight = r
      let s = w / node.width, v = mapViewport
      view = Camera(c: CGPoint(x: node.minX - (r.minX - v.midX) / s, y: node.minY - (r.minY - v.midY) / s), s: s)
    }
    let mapAlpha: CGFloat = focus == 0 ? 1 : focus == 1 ? 0 : max(0, 1 - focus * 2.4)

    let clipTop: CGFloat = model.panes.count > 1 ? 68 : 46
    // Only cut captures off at the title and the navigator when they reach that far.
    let tall = panes.contains { $0.1.minY < viewport.minY - 1 || $0.1.maxY > viewport.maxY + 1 }
    stage.frame = focus == 1 && tall ? CGRect(x: 0, y: clipTop, width: bounds.width, height: max(0, bounds.height - clipTop - (viewport.maxY < bounds.height - 100 ? 124 : 78))) : bounds
    stage.bounds = stage.frame

    // Map
    dots.isHidden = mapAlpha == 0
    if mapAlpha > 0 {
      dots.opacity = Float(mapAlpha)
      let o = project(CGPoint.zero, view)
      dots.frame = CGRect(x: o.x.truncatingRemainder(dividingBy: 20) - 20, y: o.y.truncatingRemainder(dividingBy: 20) - 20, width: bounds.width + 40, height: bounds.height + 40)
      layoutMap(view, alpha: mapAlpha, skip: flight == nil ? nil : model.screenId, shown: &shownMedia)
    } else {
      wires.path = nil
      arrowheads.path = nil
      wireHot.path = nil
    }

    // Screen
    if let g = ghost {
      for (c, r) in g.panes where !shownMedia.contains(c.id) {
        let l = mediaLayer(c)
        l.show(images.image(c, .full), blank: cg(Tokens.inset))
        l.place(r.offsetBy(dx: -18 * g.dir * g.t, dy: 0), clip: r.offsetBy(dx: -18 * g.dir * g.t, dy: 0), shadow: true)
        l.opacity = Float(1 - g.t)
        l.isHidden = false
        shownMedia.insert(c.id)
      }
    }
    var paneList: [(Capture, CGRect, CGFloat)] = []
    if let flight, let c = model.screen?.latest { paneList = [(c, flight, 1)] } else if focus == 1 {
      paneList = panes.map { c, r in
        if paneT < 1 {
          if let a = paneFrom[c.id] {
            let t = paneT
            return (c, CGRect(x: a.minX + (r.minX - a.minX) * t, y: a.minY + (r.minY - a.minY) * t, width: a.width + (r.width - a.width) * t, height: a.height + (r.height - a.height) * t), 1)
          }
          return (c, r, paneT)
        }
        if let g = ghost { return (c, r.offsetBy(dx: 18 * g.dir * (1 - g.t), dy: 0), g.t) }
        return (c, r, 1)
      }
      lastPanes = panes
    }
    let screenId = model.screenId ?? ""
    for (i, (c, r, alpha)) in paneList.enumerated() {
      let l = mediaLayer(c)
      l.show(images.image(c, .full), blank: cg(Tokens.inset))
      l.attach(c.kind == .video && focus == 1 ? model.playback.players[c.id] : nil)
      var clip = r
      if flight != nil, let node, MapLayout.isLong(c) {
        let k = r.width / node.width
        clip.size.height = min(r.height, node.height * k + (bounds.height * 1.2) * focus)
      } else if paneList.count > 1, focus == 1 {
        let v = paneViewports(2)[min(i, 1)]  // the gap between them stays, however far in you zoom
        clip = r.intersection(CGRect(x: v.minX, y: -10, width: v.width, height: bounds.height + 20))
      }
      if clip.isNull || clip.isEmpty { continue }
      l.place(r, clip: clip, shadow: true)
      l.opacity = Float(alpha)
      l.isHidden = false
      if l.superlayer?.sublayers?.last !== l { media.addSublayer(l) }
      shownMedia.insert(c.id)
      placed.insert(Placed(capture: c, screenId: screenId, rect: r, clip: clip, inMap: focus < 1), at: 0)
    }

    if focus == 1, paneList.count == 2 {
      for (i, name) in ["Before", "After"].enumerated() {
        let t = NSAttributedString(name, Tokens.label, Tokens.subtle.ns), w = t.size().width + 2, clip = paneViewports(2)[i]
        let mid = paneList[i].1.intersection(clip)
        text("pane\(i)", t, at: CGPoint(x: (mid.isNull ? clip : mid).midX - w / 2, y: 49), room: 80, alpha: paneList[i].2)
      }
    }

    for (id, l) in mediaLayers where !shownMedia.contains(id) {
      l.attach(nil)
      l.removeFromSuperlayer()
      mediaLayers[id] = nil
    }

    if focus == 1, let f = scrolled(), let r = paneList.first?.1 {
      let v = viewport, tall = max(36, v.height * v.height / r.height)
      scroller.frame = CGRect(x: bounds.width - 9, y: v.minY + (v.height - tall) * min(max(f, 0), 1), width: 6, height: tall)
      scroller.isHidden = false
    } else { scroller.isHidden = true }
    layoutMarks()
    for (id, l) in drawLayers where !used.contains(id) {
      l.removeFromSuperlayer()
      drawLayers[id] = nil
    }
    placeEditor()
    updateZoomText()
    let ready = model.mode == .map || focus == 1 && model.panes.allSatisfy(isDrawn)
    if model.panesReady != ready { model.panesReady = ready }
  }

  /// False while a capture is still loading. A file that cannot be read counts as drawn, or its notes would be stuck.
  private func isDrawn(_ c: Capture) -> Bool { mediaLayers[c.id]?.drawn == true || images.failed.contains(c.sha) }

  private func paneTarget(_ c: Capture?) -> CGRect? {
    guard let c else { return nil }
    if let hit = paneRects(look).first(where: { $0.0.id == c.id })?.1 { return hit }
    // Leaving Screen: the panes are already gone from the model, so use where they last were.
    return lastPanes.first { $0.0.id == c.id }?.1 ?? lastPanes.last?.1
  }

  private func layoutMap(_ v: Camera, alpha: CGFloat, skip: String?, shown: inout Set<String>) {
    guard let ws = model.ws else { return }
    let area = bounds.insetBy(dx: -bounds.width * 0.5, dy: -bounds.height * 0.5)
    let subtle = Tokens.subtle.ns, inkColor = Tokens.ink.ns, roomy = v.s >= CanvasView.near
    var number = 0
    let byId = Dictionary(uniqueKeysWithValues: ws.screens.map { ($0.id, $0) })
    let noted = Dictionary(grouping: ws.notes.filter { $0.status != .closed && !$0.isEmpty }) { $0.screenId ?? $0.flowId ?? $0.linkId ?? "version" }

    let far = v.s < CanvasView.near
    var lastY = -CGFloat.infinity
    for h in map.headings where !h.name.isEmpty {
      let f = headingFrame(h, v)
      guard f.maxY > -20, f.minY < bounds.height + 20 else { continue }
      if far, f.midY - lastY < 18 { continue }  // rows are closer together than their names are tall
      lastY = f.midY
      text("h\(h.id ?? "loose")", NSAttributedString(h.name, far ? Tokens.caption : Tokens.title, far ? subtle : inkColor, cut: .byTruncatingMiddle), at: f.origin, room: f.width, alpha: alpha)
      if let id = h.id, let mine = noted[id] {
        dot("hd\(id)", at: CGPoint(x: far ? f.maxX + 9 : f.maxX + 10, y: f.midY), alpha: alpha, pending: mine.contains { $0.status == .resolved })
      }
    }

    for id in map.order {
      guard let s = byId[id], let node = map.nodes[id] else { continue }
      if s.kind == .screen, !s.captures.isEmpty { number += 1 }
      let r = project(node, v)
      guard area.intersects(r) else { continue }
      let selected = id == model.screenId
      let mine = noted[id]
      if s.kind != .screen || s.latest == nil {
        drawNode(s, r, alpha: alpha, roomy: roomy)
        if s.kind != .screen, mine != nil { dot("sd\(id)", at: CGPoint(x: r.maxX - 4, y: r.minY + 4), alpha: alpha, pending: mine!.contains { $0.status == .resolved }) }
      } else if let c = s.latest {
        if id != skip {
          let l = mediaLayer(c)
          l.show(images.image(c, max(r.width, MapLayout.isLong(c) ? 0 : r.height) > 480 && bounds.intersects(r) ? .full : .thumb), blank: cg(Tokens.inset))
          l.attach(nil)
          let full = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.width / CGFloat(c.aspect))
          l.place(full, clip: r, shadow: true)
          l.opacity = Float(alpha)
          l.isHidden = false
          if l.superlayer == nil { media.addSublayer(l) }
          shown.insert(c.id)
          placed.append(Placed(capture: c, screenId: id, rect: full, clip: r, inMap: true))
        }
        // Far out, a caption shows for the selected screen only, and only where it does not cover the next row.
        let caption = CGRect(x: r.minX, y: r.maxY, width: 210, height: 30)
        if roomy || selected && !map.nodes.contains(where: { $0.key != id && project($0.value, v).intersects(caption) }) {
          var y = r.maxY + 8
          let name = NSMutableAttributedString(attributedString: NSAttributedString("\(number)  ", Tokens.counter, subtle, cut: .byTruncatingMiddle))
          if c.kind == .video { name.append(NSAttributedString("\u{25B6}\u{FE0E}  ", Tokens.caption, subtle, cut: .byTruncatingMiddle)) }
          name.append(NSAttributedString(roomy ? s.title : s.fullTitle, Tokens.control, inkColor, cut: .byTruncatingMiddle))
          let room = roomy ? max(60, min(220, (map.room[id] ?? 400) * v.s - 24)) - (mine == nil ? 0 : 16) : 200
          text(roomy ? "t\(id)" : "tf\(id)", name, at: CGPoint(x: r.minX + (roomy ? 0 : 5), y: y), room: room, alpha: alpha, back: !roomy, front: !roomy)
          if let mine { dot("sd\(id)", at: CGPoint(x: r.minX + min(room, name.size().width + 2) + (roomy ? 9 : 18), y: y + 9), alpha: alpha, pending: mine.contains { $0.status == .resolved }, front: !roomy) }
          y += 18
          let second = [s.state, MapLayout.isLong(c) ? "Long page" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
          if roomy, !second.isEmpty { text("g\(id)", NSAttributedString(second, Tokens.caption, subtle), at: CGPoint(x: r.minX, y: y), room: room, alpha: alpha) }
        } else if let mine {
          dot("sd\(id)", at: CGPoint(x: r.midX, y: r.maxY + 10), alpha: alpha, pending: mine.contains { $0.status == .resolved })
        }
      }
      if selected {
        outline.isHidden = skip != nil || model.mode == .screen
        outline.opacity = Float(alpha)
        outline.path = CGPath(roundedRect: r.insetBy(dx: -5, dy: -5), cornerWidth: 5, cornerHeight: 5, transform: nil)
      }
    }

    let lines = CGMutablePath(), heads = CGMutablePath(), hot = CGMutablePath()
    let o = project(CGPoint.zero, v)
    var t = CGAffineTransform(a: v.s, b: 0, c: 0, d: v.s, tx: o.x, ty: o.y)
    for w in map.wires {
      guard let p = w.path.copy(using: &t), area.intersects(p.boundingBox.insetBy(dx: -2, dy: -2)) else { continue }
      lines.addPath(p)
      if w.id == hoverWire || model.selectedNoteId.flatMap({ model.note($0)?.linkId }) == w.id { hot.addPath(p) }
      let e = project(w.end, v), k = min(7, max(4, 9 * v.s))
      heads.move(to: CGPoint(x: e.x + cos(w.angle) * k, y: e.y + sin(w.angle) * k))
      for side in [CGFloat(2.4), -2.4] { heads.addLine(to: CGPoint(x: e.x + cos(w.angle + side) * k * 0.9, y: e.y + sin(w.angle + side) * k * 0.9)) }
      heads.closeSubpath()
      let has = noted[w.id]
      if roomy || has != nil || w.id == hoverWire {
        let p = project(w.labelAt, v)
        let label = w.label.isEmpty && w.id == hoverWire ? "\(byId[w.from]?.title ?? "") to \(byId[w.to]?.title ?? "")" : w.label
        let s = NSAttributedString(label, Tokens.caption, subtle)
        let width = min(max(60, w.labelRoom * v.s), s.size().width + 2)
        if !label.isEmpty, roomy || w.id == hoverWire { text("w\(w.id)", s, at: CGPoint(x: p.x - width / 2, y: p.y - 7), room: width, alpha: alpha, back: true) }
        if let has { dot("wd\(w.id)", at: CGPoint(x: p.x + (label.isEmpty || !roomy ? 0 : width / 2 + 10), y: p.y + (roomy ? 0 : 12)), alpha: alpha, pending: has.contains { $0.status == .resolved }) }
      }
    }
    wires.path = lines
    arrowheads.path = heads
    wireHot.path = hot
    for l in [wires, arrowheads, wireHot] { l.opacity = Float(alpha) }
    if model.screenId.flatMap({ map.nodes[$0] }) == nil { outline.isHidden = true }
  }

  private func dot(_ id: String, at p: CGPoint, alpha: CGFloat, pending: Bool, front: Bool = false) {
    let c = cg(pending ? Tokens.pending : Tokens.accent)
    draw(id, in: front ? pins : words, frame: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8), key: "dot\(pending)", alpha: alpha) { ctx, s in
      ctx.setFillColor(c)
      ctx.fillEllipse(in: CGRect(origin: .zero, size: s).insetBy(dx: 0.5, dy: 0.5))
    }
  }

  private func drawNode(_ s: Screen, _ r: CGRect, alpha: CGFloat, roomy: Bool) {
    let fill = cg(Tokens.surface), line = cg(Tokens.muted), title = NSAttributedString(s.title, Tokens.control, Tokens.ink.ns, align: .center, wrap: true)
    let decision = s.kind == .decision
    draw("n\(s.id)", in: shapes, frame: r.insetBy(dx: -1, dy: -1), key: "\(s.title)\(s.kind.rawValue)\(roomy)", alpha: alpha) { ctx, size in
      let b = CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
      let p = CGMutablePath()
      if decision {
        let k = min(24, b.width * 0.16)
        p.addLines(between: [
          CGPoint(x: b.minX, y: b.midY), CGPoint(x: b.minX + k, y: b.minY), CGPoint(x: b.maxX - k, y: b.minY), CGPoint(x: b.maxX, y: b.midY),
          CGPoint(x: b.maxX - k, y: b.maxY), CGPoint(x: b.minX + k, y: b.maxY),
        ])
        p.closeSubpath()
      } else {
        let k = min(10, b.height / 2)
        p.addRoundedRect(in: b, cornerWidth: k, cornerHeight: k)
      }
      ctx.addPath(p)
      ctx.setFillColor(fill)
      ctx.fillPath()
      ctx.addPath(p)
      ctx.setStrokeColor(line)
      ctx.setLineWidth(1.25)
      ctx.setLineJoin(.round)
      ctx.strokePath()
      guard roomy else { return }
      let room = CGRect(x: b.minX + 20, y: b.minY + 4, width: b.width - 40, height: b.height - 8)
      let h = min(room.height, title.boundingRect(with: room.size, options: [.usesLineFragmentOrigin]).height)
      title.draw(with: CGRect(x: room.minX, y: room.midY - h / 2, width: room.width, height: h + 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
  }

  private func visibleNotes(_ p: Placed) -> [Note] {
    model.notes(on: p.screenId).filter { n in
      guard n.captureId == p.capture.id, !n.marks.isEmpty, n.status != .closed || n.id == model.selectedNoteId else { return false }
      if p.capture.kind == .video, !p.inMap, let t = n.time, n.id != model.editingId {
        let now = model.playback.time
        if let u = n.until { return now > t - 0.01 && now < u + 0.01 }  // all through its stretch
        return abs((n.markedAt ?? t) - now) <= 0.35
      }
      return true
    }
  }

  private func layoutMarks() {
    let path = CGMutablePath(), hot = CGMutablePath(), leads = CGMutablePath()
    var taken: [CGRect] = []
    /// Notes about nearly the same spot. The first three get pins, the rest share a count.
    var groups: [(at: CGPoint, room: CGRect, shown: Int, more: [String])] = []
    let moving = focus > 0 && focus < 1

    /// The closest free place for a pin, keeping 32 points between pins so each is easy to hit.
    func place(_ c: CGPoint, _ size: CGSize, in room: CGRect) -> CGRect {
      func rect(_ dx: CGFloat, _ dy: CGFloat) -> CGRect {
        let x = min(max(c.x + dx, room.minX + size.width / 2), room.maxX - size.width / 2), y = min(max(c.y + dy, room.minY + size.height / 2), room.maxY - size.height / 2)
        return CGRect(x: x - size.width / 2, y: y - size.height / 2, width: size.width, height: size.height)
      }
      let steps: [(CGFloat, CGFloat)] = [
        (0, 0), (32, 0), (0, 32), (0, -32), (-32, 0), (32, 32), (32, -32), (-32, 32), (-32, -32), (64, 0), (0, 64), (0, -64), (-64, 0), (64, 32), (64, -32), (32, 64), (-32, 64), (96, 0), (0, 96), (0, -96),
      ]
      let options = steps.map { rect($0.0, $0.1) }
      return options.first { r in !taken.contains { $0.insetBy(dx: -4, dy: -4).intersects(r) } } ?? options[0]
    }
    func pill(_ ctx: CGContext, _ r: CGRect, _ c: CGColor) {
      ctx.addPath(CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil))
      ctx.setFillColor(c)
      ctx.fillPath()
    }

    if !model.marksHidden && !moving && ghost == nil {
      for p in placed {
        // Thumbnails only show the mark being made. The dots under them stand for the rest.
        let list = p.rect.width >= 160 ? visibleNotes(p) : visibleNotes(p).filter { $0.id == model.editingId }
        let half = !p.inMap && placed.count == 2 && p.clip.width < p.rect.width - 1 ? p.clip : nil
        let window = stage.frame.intersection(bounds).insetBy(dx: 4, dy: 4), room = half.map { $0.insetBy(dx: 2, dy: 0).intersection(window) } ?? window
        for n in list {
          var box = CGRect.null, inView = false
          for (i, m) in n.marks.enumerated() {
            var m = m
            if case .move(let id, let k, _, _, _, _) = drag, id == n.id, k == i, let d = draftMark { m = d.0 }
            if p.clip.height < p.rect.height - 1, p.rect.minY + m.bounds.y * p.rect.height > p.clip.maxY { continue }
            var s = MarkShape.stroke(m, in: p.rect)
            if let half, !half.contains(s.boundingBox) { s = s.lineIntersection(CGPath(rect: half, transform: nil)) }
            if s.isEmpty { continue }
            path.addPath(s)
            if i == 0 { box = s.boundingBox }
            inView = inView || s.boundingBox.intersects(room)
            if let sel = selectedMark, sel.note == n.id, sel.index == i { hot.addRect(s.boundingBox.insetBy(dx: -7, dy: -7)) }
          }
          guard let first = n.marks.first, !box.isNull, inView else { continue }
          let c = MarkShape.pin(first, in: p.rect)
          if c.y - 12 > p.clip.maxY { continue }
          let sel = n.id == model.selectedNoteId || n.id == model.editingId
          if let g = groups.firstIndex(where: { hypot($0.at.x - c.x, $0.at.y - c.y) < 40 }) {
            if groups[g].shown >= 3, !sel { groups[g].more.append(n.id); continue }
            groups[g].shown += 1
          } else { groups.append((c, room, 1, [])) }
          let label = String(n.id.dropFirst())
          let w = max(23, 13 + CGFloat(label.count) * 7)
          let r = place(c, CGSize(width: w, height: 23), in: room)
          taken.append(r)
          if hypot(r.midX - c.x, r.midY - c.y) > 16 {
            // The pin had to move, so a line leads back to the mark.
            var tip = c
            if case .point = first { tip = CGPoint(x: c.x - 13, y: c.y + 13) }
            leads.move(to: CGPoint(x: r.midX, y: r.midY))
            leads.addLine(to: tip)
          }
          pinRects.append((n.id, r.insetBy(dx: min(0, (w - 32) / 2), dy: -4.5)))
          let fill = cg(n.status == .resolved ? Tokens.fixPin : Tokens.pin)
          let num = NSAttributedString(string: label, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white])
          draw("pin\(n.id)", in: pins, frame: r.insetBy(dx: -3, dy: -3), key: "\(label)\(sel)\(n.status.rawValue)") { ctx, size in
            let b = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
            pill(ctx, b.insetBy(dx: sel ? -2.5 : -1, dy: sel ? -2.5 : -1), CGColor(srgbRed: 0.08, green: 0.1, blue: 0.12, alpha: sel ? 0.85 : 0.53))
            pill(ctx, b, .white)
            pill(ctx, b.insetBy(dx: 2, dy: 2), fill)
            let t = num.size()
            num.draw(at: CGPoint(x: b.midX - t.width / 2, y: b.midY - t.height / 2))
          }
        }
      }
      for g in groups where !g.more.isEmpty {
        let label = "+\(g.more.count)", w = max(28, 15 + CGFloat(label.count) * 7), r = place(g.at, CGSize(width: w, height: 23), in: g.room)
        taken.append(r)
        let id = "+" + g.more.joined(separator: ",")
        pinRects.append((id, r.insetBy(dx: min(0, (w - 32) / 2), dy: -4.5)))
        leads.move(to: CGPoint(x: r.midX, y: r.midY))
        leads.addLine(to: g.at)
        let num = NSAttributedString(string: label, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor(srgbRed: 0.137, green: 0.149, blue: 0.169, alpha: 1)])
        draw("pin\(id)", in: pins, frame: r.insetBy(dx: -3, dy: -3), key: label) { ctx, size in
          let b = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
          pill(ctx, b.insetBy(dx: -1, dy: -1), CGColor(srgbRed: 0.08, green: 0.1, blue: 0.12, alpha: 0.53))
          pill(ctx, b, .white)
          let t = num.size()
          num.draw(at: CGPoint(x: b.midX - t.width / 2, y: b.midY - t.height / 2))
        }
      }
    }
    if let (m, r) = draftMark, case .draw = drag { path.addPath(MarkShape.stroke(m, in: r)) }
    for l in [inkEdge, inkWhite, ink] { l.path = path }
    for l in [leadEdge, lead] { l.path = leads }
    inkHot.path = hot
    outline.isHidden = outline.isHidden || model.mode == .screen
    if model.mode == .map, focus == 0 { outline.isHidden = model.screenId.flatMap { map.nodes[$0] } == nil }
  }

  /// Lists the notes behind a count.
  private func showMore(_ ids: String, with e: NSEvent) {
    let m = NSMenu()
    for id in ids.dropFirst().split(separator: ",").map(String.init) {
      guard let n = model.note(id) else { continue }
      m.addItem(BlockItem("\(id.dropFirst())  \(n.body.isEmpty ? "Marked area" : String(n.body.prefix(48)).replacingOccurrences(of: "\n", with: " "))") { self.model.edit(note: id) })
    }
    NSMenu.popUpContextMenu(m, with: e, for: self)
  }

  private func updateZoomText() {
    let pct: CGFloat
    if model.mode == .map { pct = cam.s } else if let (c, r) = paneRects(look).first, c.width > 0 { pct = r.width / CGFloat(c.width) } else { pct = 1 }
    let s = "\(Int((pct * 100).rounded()))%"
    if model.zoomText != s { model.zoomText = s }
  }

  // MARK: - Note editor

  /// Keeps the text box beside its mark, in the free space next to the capture when there is some.
  private func placeEditor() {
    guard let host = editorHost else { return }
    guard let id = model.editingId, let n = model.note(id) else {
      host.isHidden = true
      return
    }
    let w: CGFloat = 256, h = max(80, host.fittingSize.height)
    let area = bounds.insetBy(dx: 8, dy: 8)
    var anchor = CGRect(x: bounds.midX, y: 60, width: 0, height: 0)
    var free = anchor
    if let p = placed.first(where: { $0.screenId == n.screenId && (n.captureId == nil || $0.capture.id == n.captureId) }) {
      free = p.clip
      if let m = n.marks.first {
        anchor = MarkShape.stroke(m, in: p.rect).boundingBox.union(pinRects.first { $0.note == id }?.rect ?? .null)
      } else {
        anchor = CGRect(x: p.clip.maxX, y: max(p.clip.minY, 60) + 24, width: 0, height: 0)
      }
    } else if let s = n.screenId, let r = map.nodes[s] {
      anchor = project(r, cam)
      free = anchor
    } else if let l = n.linkId, let wire = map.wires.first(where: { $0.id == l }) {
      let p = project(wire.labelAt, cam)
      anchor = CGRect(x: p.x - 20, y: p.y, width: 40, height: 10)
      free = anchor
    } else if let f = n.flowId, let head = map.headings.first(where: { $0.id == f }) {
      let r = headingFrame(head, cam)
      anchor = CGRect(x: r.minX, y: r.maxY + 4, width: 120, height: 0)
      free = anchor
    } else {
      // A note on the version hangs from its button.
      model.editInPanel = false
      host.frame = CGRect(x: bounds.maxX - 16 - w, y: 50, width: w, height: h)
      host.isHidden = false
      return
    }
    // With the notes panel open there may be no room beside the capture. Then you write in the panel.
    let tight = model.mode == .screen && model.notesOpen && max(area.maxX - free.maxX, free.minX - area.minX - 60) < 280
    if tight != model.editInPanel {
      model.editInPanel = tight
      focusEditor()
    }
    if tight { host.isHidden = true; return }
    let y = anchor.minY - 24
    var tailRight: Bool?
    if case .arrow(let a, let b)? = n.marks.first, abs(a.x - b.x) > 0.01 { tailRight = a.x > b.x }
    var x: CGFloat
    if free.maxX + 16 + w <= area.maxX { x = max(free.maxX, anchor.maxX) + 16 } else if free.minX - 16 - w >= area.minX + 60 { x = min(free.minX, anchor.minX) - 16 - w } else if let right = tailRight, right ? anchor.maxX + 16 + w <= area.maxX : anchor.minX - 16 - w >= area.minX + 60 {
      x = right ? anchor.maxX + 16 : anchor.minX - 16 - w  // keep clear of what the arrow points at
    } else if area.maxX - anchor.maxX >= anchor.minX - area.minX { x = anchor.maxX + 16 } else { x = anchor.minX - 16 - w }
    var top = min(max(y, area.minY), area.maxY - h - 60)
    if x < area.minX || x + w > area.maxX {
      // No room beside a wide mark, so go under or over it.
      x = min(max(anchor.midX - w / 2, area.minX), area.maxX - w)
      top = anchor.maxY + 12 + h <= area.maxY - 60 ? anchor.maxY + 12 : max(area.minY, anchor.minY - 12 - h)
    }
    host.frame = CGRect(x: x.rounded(), y: top.rounded(), width: w, height: h)
    host.isHidden = false
  }

  func editorResized() { placeEditor() }

  // MARK: - Hit testing

  private func hitPin(_ p: CGPoint) -> String? {
    model.marksHidden ? nil : pinRects.filter { $0.rect.contains(p) }.min { hypot($0.rect.midX - p.x, $0.rect.midY - p.y) < hypot($1.rect.midX - p.x, $1.rect.midY - p.y) }?.note
  }
  private func hitCapture(_ p: CGPoint) -> Placed? { placed.first { $0.clip.contains(p) && (model.mode == .map || stage.frame.contains(p)) } }
  private func hitMark(_ p: CGPoint) -> (note: String, index: Int, on: Placed)? {
    guard !model.marksHidden, let cap = hitCapture(p), cap.rect.width >= 160 else { return nil }
    for n in visibleNotes(cap).reversed() {
      for (i, m) in n.marks.enumerated().reversed() {
        let s = MarkShape.stroke(m, in: cap.rect)
        if s.copy(strokingWithWidth: 14, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p) { return (n.id, i, cap) }
      }
    }
    return nil
  }
  private func hitWire(_ p: CGPoint) -> MapLayout.Wire? {
    guard model.mode == .map else { return nil }
    let q = unproject(p)
    return map.wires.first { w in
      let l = project(w.labelAt, cam)
      if !w.label.isEmpty, cam.s >= CanvasView.near, CGRect(x: l.x - 30, y: l.y - 9, width: 60, height: 18).contains(p) { return true }
      return w.path.copy(strokingWithWidth: 16 / cam.s, lineCap: .butt, lineJoin: .round, miterLimit: 1).contains(q)
    }
  }
  private func hitHeading(_ p: CGPoint) -> String? {
    guard model.mode == .map else { return nil }
    return map.headings.first { $0.id != nil && headingFrame($0, cam).insetBy(dx: -6, dy: -6).contains(p) }?.id
  }
  private func hitTitle(_ p: CGPoint) -> String? {
    guard model.mode == .map else { return nil }
    return map.order.first { id in
      guard let r = map.nodes[id].map({ project($0, cam) }) else { return false }
      return cam.s >= CanvasView.near && CGRect(x: r.minX, y: r.maxY + 2, width: max(60, min(220, (map.room[id] ?? 400) * cam.s - 24)), height: 24).contains(p)
    }
  }
  private func hitNode(_ p: CGPoint) -> String? {
    guard model.mode == .map else { return nil }
    return map.order.last { map.nodes[$0].map { project($0, cam).contains(p) } ?? false }
  }

  private func norm(_ p: CGPoint, _ r: CGRect) -> Pt { Pt(Double(min(max((p.x - r.minX) / r.width, 0), 1)), Double(min(max((p.y - r.minY) / r.height, 0), 1))) }

  // MARK: - Mouse

  override func mouseDown(with e: NSEvent) {
    window?.makeFirstResponder(self)
    model.tips.dismiss()
    let p = convert(e.locationInWindow, from: nil)
    pendingPin?.cancel()
    stopMotion()
    selectedMark = nil
    if spaceDown {
      spaceUsed = true
      drag = .pan(last: p, moved: true, hit: nil)
      NSCursor.closedHand.set()
      return
    }
    if e.modifierFlags.contains(.control) { return rightMouseDown(with: e) }
    if let id = hitPin(p) {
      if id.hasPrefix("+") { return showMore(id, with: e) }
      if model.editingId != id { model.edit(note: id) }
      return
    }
    if model.editingId != nil { model.closeEditor() }
    let cap = hitCapture(p)
    if model.tool == .select {
      if let h = hitMark(p), let n = model.note(h.note) {
        selectedMark = (h.note, h.index)
        drag = .move(note: h.note, index: h.index, from: p, on: h.on, original: n.marks[h.index], moved: false)
        layoutScene()
        return
      }
      drag = .pan(last: p, moved: false, hit: cap)
      return
    }
    if let cap, isDrawn(cap.capture), !(model.mode == .map && cap.rect.width < 200 && e.clickCount > 1) {
      if model.playback.playing { model.playback.pause() }
      model.marksHidden = false  // you are about to add one, so show it
      drag = .draw(on: cap, points: [p], time: cap.capture.kind == .video ? (cap.inMap ? 0 : model.playback.time) : nil)
      return
    }
    drag = .pan(last: p, moved: false, hit: cap)
  }

  override func mouseDragged(with e: NSEvent) {
    let p = convert(e.locationInWindow, from: nil)
    switch drag {
    case .none: break
    case .pan(let last, let moved, let hit):
      if !moved, hypot(p.x - last.x, p.y - last.y) < 4 { return }
      NSCursor.closedHand.set()
      drag = .pan(last: p, moved: true, hit: hit)
      pan(p.x - last.x, p.y - last.y)
    case .draw(let on, var points, let time):
      if let l = points.last, hypot(p.x - l.x, p.y - l.y) >= 2 { points.append(p) }
      drag = .draw(on: on, points: points, time: time)
      draftMark = mark(points, on.rect, shift: e.modifierFlags.contains(.shift)).map { ($0, on.rect) }
      layoutScene()
    case .move(let note, let i, let from, let on, let original, let moved):
      if !moved, hypot(p.x - from.x, p.y - from.y) < 3 { return }
      let b = original.bounds
      let dx = min(max((p.x - from.x) / on.rect.width, -b.x), 1 - b.maxX), dy = min(max((p.y - from.y) / on.rect.height, -b.y), 1 - b.maxY)
      draftMark = (original.moved(dx: dx, dy: dy), on.rect)
      drag = .move(note: note, index: i, from: from, on: on, original: original, moved: true)
      layoutScene()
    }
  }

  override func mouseUp(with e: NSEvent) {
    let p = convert(e.locationInWindow, from: nil)
    let was = drag, made = draftMark
    drag = .none
    draftMark = nil
    updateCursor(p)
    switch was {
    case .none: break
    case .pan(_, let moved, let hit):
      if moved { break }
      click(p, on: hit, count: e.clickCount)
    case .draw(let on, let points, let time):
      let travel = points.map { hypot($0.x - points[0].x, $0.y - points[0].y) }.max() ?? 0
      if travel < 4 {
        if model.mode == .map {
          if e.clickCount > 1 || (on.rect.width < 200 && model.tool == .pin) { model.go(to: on.screenId); return }
          if model.tool == .pin {
            // Wait, in case this is the first half of a double click.
            pendingPin = Task { [weak self] in
              try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
              if !Task.isCancelled, let self { self.model.add(mark: .point(self.norm(points[0], on.rect)), screen: on.screenId, capture: on.capture, time: time) }
            }
            return
          }
        }
        model.add(mark: .point(norm(points[0], on.rect)), screen: on.screenId, capture: on.capture, time: time)
      } else if model.tool == .pin {
        // A drag with the pin tool still means "here".
        model.add(mark: .point(norm(p, on.rect)), screen: on.screenId, capture: on.capture, time: time)
      } else if let m = mark(points, on.rect, shift: e.modifierFlags.contains(.shift)) {
        model.add(mark: m, screen: on.screenId, capture: on.capture, time: time)
      }
    case .move(let note, let i, _, _, _, let moved):
      if moved, let m = made?.0, var marks = model.note(note)?.marks, marks.indices.contains(i) {
        marks[i] = m
        model.setMarks(marks, on: note)
      } else if e.clickCount > 1 { model.edit(note: note) }
    }
    layoutScene()
  }

  private func click(_ p: CGPoint, on cap: Placed?, count: Int) {
    if model.mode == .screen {
      if count == 2, cap != nil { look.fitted ? toggleActual(p) : fit() }
      return
    }
    if let id = hitTitle(p) ?? (count > 1 || (cap?.rect.width ?? 999) < 200 ? cap?.screenId : nil) {
      if model.ws?.screens.first(where: { $0.id == id })?.latest != nil { return model.go(to: id) }
    }
    if let n = hitNode(p), let s = model.ws?.screens.first(where: { $0.id == n }) {
      if s.latest == nil || s.kind != .screen { model.go(to: n); note(for: \.screenId, n) { self.model.addScreenNote() } }
      return
    }
    if let f = hitHeading(p) { return note(for: \.flowId, f) { self.model.addFlowNote(f) } }
    if let w = hitWire(p) { return note(for: \.linkId, w.id) { self.model.addLinkNote(w.id) } }
  }

  /// Opens the note that is already there, or starts one.
  private func note(for key: KeyPath<Note, String?>, _ id: String, add: () -> Void) {
    if let n = model.ws?.notes.first(where: { $0[keyPath: key] == id && $0.status != .closed }) { model.edit(note: n.id) } else { add() }
  }

  private func toggleActual(_ p: CGPoint) {
    guard let c = model.panes.first else { return }
    let r = paneRects(look)[0].1, v = paneViewports(model.panes.count)[0]
    var l = look
    let k = CGFloat(c.width) / r.width
    l.zoom = look.zoom * (abs(k - 1) < 0.05 ? 2 : k)
    l.cx = (p.x - r.minX) / r.width - (p.x - v.midX) / (r.width * l.zoom / look.zoom)
    l.cy = (p.y - r.minY) / r.height - (p.y - v.midY) / (r.height * l.zoom / look.zoom)
    (l.fitted, l.wide) = (false, false)
    glide(to: l)
  }

  private func mark(_ pts: [CGPoint], _ r: CGRect, shift: Bool) -> Mark? {
    guard let a = pts.first, var b = pts.last else { return nil }
    if shift, model.tool == .box || model.tool == .ellipse {
      let d = max(abs(b.x - a.x), abs(b.y - a.y))
      b = CGPoint(x: a.x + (b.x < a.x ? -d : d), y: a.y + (b.y < a.y ? -d : d))
    }
    let p = norm(a, r), q = norm(b, r)
    let box = URect(x: min(p.x, q.x), y: min(p.y, q.y), w: abs(q.x - p.x), h: abs(q.y - p.y))
    switch model.tool {
    case .box: return .box(box)
    case .ellipse: return .ellipse(box)
    case .arrow: return .arrow(from: p, to: q)
    case .pen: return .pen(pts.map { norm($0, r) })
    case .pin, .select: return .point(q)
    }
  }

  override func mouseMoved(with e: NSEvent) { updateCursor(convert(e.locationInWindow, from: nil)) }
  override func mouseExited(with e: NSEvent) {
    NSCursor.arrow.set()
    if hoverWire != nil { hoverWire = nil; layoutScene() }
  }

  private func updateCursor(_ p: CGPoint) {
    if let host = editorHost, !host.isHidden, host.frame.contains(p) { return }
    let wire = hitCapture(p) == nil ? hitWire(p)?.id : nil
    if wire != hoverWire { hoverWire = wire; layoutScene() }
    if spaceDown { NSCursor.openHand.set() } else if hitPin(p) != nil || wire != nil || hitHeading(p) != nil { NSCursor.pointingHand.set() } else if let c = hitCapture(p) {
      if model.mode == .map, c.rect.width < 200, model.tool == .pin || model.tool == .select { NSCursor.pointingHand.set() } else if model.tool == .select { (hitMark(p) != nil ? NSCursor.openHand : .arrow).set() } else { NSCursor.crosshair.set() }
    } else { NSCursor.arrow.set() }
  }

  override func rightMouseDown(with e: NSEvent) {
    let p = convert(e.locationInWindow, from: nil)
    let m = NSMenu()
    func item(_ title: String, _ run: @escaping () -> Void) { m.addItem(BlockItem(title, run)) }
    if let id = hitPin(p) ?? hitMark(p)?.note, let n = model.note(id) {
      item("Edit note") { self.model.edit(note: id) }
      item("Add mark") { self.model.armExtraMark(id) }
      if n.status == .resolved { item("Accept fix") { self.model.accept(id) }; item("Reopen") { self.model.reopen(id) } }
      m.addItem(.separator())
      item("Delete note") { self.model.removeNote(id) }
    } else if let c = hitCapture(p) {
      if model.mode == .map { item("Open") { self.model.go(to: c.screenId) } }
      item("Add screen note") { if self.model.screenId != c.screenId { self.model.go(to: c.screenId) }; self.model.addScreenNote() }
      item("Show notes") { self.model.setNotes(open: true) }
      m.addItem(.separator())
      item("Mark as looks good") { self.model.setVerdict(.good, on: c.screenId) }
      item("Mark as needs work") { self.model.setVerdict(.needsWork, on: c.screenId) }
      item("Mark as not reviewed") { self.model.setVerdict(.unreviewed, on: c.screenId) }
      if !self.model.clearable(c.screenId, everywhere: false).isEmpty {
        m.addItem(.separator())
        item("Clear notes on this screen…") { self.model.startClearing(c.screenId) }
      }
      m.addItem(.separator())
      item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: c.capture.file)]) }
      m.addItem(.separator())
      item("Delete screen…") { self.model.ask(delete: c.screenId) }
    } else if let f = hitHeading(p) {
      item("Add note") { self.model.addFlowNote(f) }
      m.addItem(.separator())
      item("Delete flow…") { self.model.ask(delete: f) }
    } else if let w = hitWire(p) {
      item("Add note") { self.model.addLinkNote(w.id) }
    } else if model.mode == .map {
      item("Add version note") { self.model.addVersionNote() }
      item("Fit") { self.fit() }
    } else { return }
    NSMenu.popUpContextMenu(m, with: e, for: self)
  }

  // MARK: - Trackpad and wheel

  override func scrollWheel(with e: NSEvent) {
    if momentumLock, !e.momentumPhase.isEmpty { return }
    if e.momentumPhase.isEmpty { momentumLock = false }
    let p = convert(e.locationInWindow, from: nil)
    let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 32
    if e.modifierFlags.contains(.command) { return zoom(by: exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.1)), at: p) }
    var dx = e.scrollingDeltaX * k, dy = e.scrollingDeltaY * k
    if e.modifierFlags.contains(.shift), dx == 0 { swap(&dx, &dy) }
    if dx == 0, dy == 0 { return }
    stopMotion()
    pan(dx, dy)
  }
  override func magnify(with e: NSEvent) { zoom(by: 1 + e.magnification, at: convert(e.locationInWindow, from: nil)) }
  override func smartMagnify(with e: NSEvent) { look.fitted ? toggleActual(convert(e.locationInWindow, from: nil)) : fit() }

  // MARK: - Keys

  override func keyDown(with e: NSEvent) {
    let chars = e.charactersIgnoringModifiers?.lowercased() ?? "", mods = e.modifierFlags.intersection([.command, .option, .control])
    guard mods.isEmpty else { return super.keyDown(with: e) }
    let shift = e.modifierFlags.contains(.shift)
    switch e.keyCode {
    case 49:
      if !e.isARepeat { spaceDown = true; spaceUsed = false; NSCursor.openHand.set() }
      return
    case 53: cancel(); return
    case 123: model.step(-1); return
    case 124: shift ? model.nextUnreviewed() : model.step(1); return
    case 51, 117: deleteSelection(); return
    case 116: page(-0.9); return
    case 121: page(0.9); return
    case 115: edge(0); return
    case 119: edge(1); return
    case 36, 76:
      if model.mode == .map, let id = model.screenId { model.go(to: id) } else if let id = model.selectedNoteId, model.fixNote == nil { model.edit(note: id) }
      return
    default: break
    }
    if let t = Tool.allCases.first(where: { $0.key == chars }) { model.tool = t; return }
    switch chars {
    case "g": if !e.isARepeat { model.looksGood() }
    case "m": model.setMode(model.mode == .map ? .screen : .map)
    case "c": model.toggleCompare()
    case "h": model.marksHidden.toggle()
    case "n": shift && !model.playback.players.isEmpty ? model.addWholeNote() : model.addScreenNote()
    case "?", "/": model.helpOpen = true
    case ",": model.playback.step(-1)
    case ".": model.playback.step(1)
    case "[": if !model.playback.players.isEmpty { model.startRange() }
    case "]": if !model.playback.players.isEmpty { model.endRange() }
    case "l": model.playback.set(looping: !model.playback.looping && !model.playback.players.isEmpty)
    default: super.keyDown(with: e)
    }
  }
  override func keyUp(with e: NSEvent) {
    guard e.keyCode == 49 else { return super.keyUp(with: e) }
    if spaceDown, !spaceUsed, !model.playback.players.isEmpty { model.playback.toggle() }
    spaceDown = false
    if let w = window { updateCursor(convert(w.mouseLocationOutsideOfEventStream, from: nil)) }
  }

  private func cancel() {
    if case .none = drag {} else {
      drag = .none
      draftMark = nil
      return layoutScene()
    }
    if selectedMark != nil { selectedMark = nil; return layoutScene() }
    model.escape()
  }
  private func deleteSelection() {
    guard let s = selectedMark, var marks = model.note(s.note)?.marks, marks.indices.contains(s.index) else { return }
    selectedMark = nil
    marks.remove(at: s.index)
    model.setMarks(marks, on: s.note)
  }
  private func page(_ k: CGFloat) {
    guard model.mode == .screen, let r = paneRects(look).first?.1 else { return }
    var l = look
    l.cy += viewport.height * k / r.height
    glide(to: l)
  }
  private func edge(_ y: CGFloat) {
    var l = look
    l.cy = y
    if model.mode == .screen { glide(to: l) }
  }

  // MARK: - Accessibility

  override func accessibilityChildren() -> [Any]? {
    guard let window else { return super.accessibilityChildren() }
    func element(_ r: CGRect, _ role: NSAccessibility.Role, _ label: String) -> NSAccessibilityElement {
      let e = NSAccessibilityElement()
      e.setAccessibilityParent(self)
      e.setAccessibilityRole(role)
      e.setAccessibilityLabel(label)
      e.setAccessibilityFrame(window.convertToScreen(convert(r, to: nil)))
      return e
    }
    var out: [Any] = placed.reversed().map { p in
      let s = model.ws?.screens.first { $0.id == p.screenId }
      let i = model.reviewable.firstIndex { $0.id == p.screenId }.map { ", screen \($0 + 1) of \(model.reviewable.count)" } ?? ""
      return element(p.clip, .image, "\(s?.fullTitle ?? "Screen")\(i), \((s?.verdict ?? .unreviewed).spoken)")
    }
    out += pinRects.map { pin in
      if pin.note.hasPrefix("+") { return element(pin.rect, .button, "\(pin.note.split(separator: ",").count) more notes here") }
      let n = model.note(pin.note)
      return element(pin.rect, .button, "Note \(pin.note.dropFirst()), \(n?.marks.first?.name ?? "mark"), \(n?.status.title.lowercased() ?? ""). \(n?.body ?? "")")
    }
    if let host = editorHost, !host.isHidden { out.append(host) }
    return out
  }
}

final class BlockItem: NSMenuItem {
  private let run: () -> Void
  init(_ title: String, key: String = "", _ run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(fire), keyEquivalent: key)
    target = self
  }
  required init(coder: NSCoder) { fatalError() }
  @objc private func fire() { run() }
}

extension NSView {
  func firstDescendant<T: NSView>(_ type: T.Type, where ok: (T) -> Bool = { _ in true }) -> T? {
    for v in subviews {
      if let hit = v as? T, ok(hit) { return hit }
      if let hit = v.firstDescendant(type, where: ok) { return hit }
    }
    return nil
  }
}

extension Verdict {
  var spoken: String { switch self { case .unreviewed: "not reviewed"; case .good: "looks good"; case .needsWork: "needs work" } }
}
extension NoteStatus {
  var title: String { switch self { case .open: "Open"; case .inProgress: "In progress"; case .resolved: "Resolved"; case .closed: "Closed" } }
}
extension Tokens {
  /// Pins of resolved notes, on any capture.
  static let fixPin = Swatch(0x8d590a)
}
