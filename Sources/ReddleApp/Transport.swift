import AppKit
import ReddleCore
import SwiftUI

/// Playing, stepping, picking a stretch and starting a note, all in one bar.
struct Transport: View {
  @Bindable var model: AppModel
  var width: CGFloat
  @State private var held: Track.Held?

  var body: some View {
    let p = model.playback, places = p.fine ? 3 : 2, clock: CGFloat = 48 + (p.duration >= 3600 ? 20 : 0) + (p.fine ? 14 : 7)
    HStack(spacing: 4) {
      icon("backward.frame", "Previous frame", ",") { p.step(-1) }
      icon(p.playing ? "pause.fill" : "play.fill", p.playing ? "Pause" : "Play", "Space") { p.toggle() }
      icon("forward.frame", "Next frame", ".") { p.step(1) }
      Text(Store.timecode(p.time, places: p.playing ? 1 : places)).face(Tokens.counter).frame(width: clock, alignment: .trailing).padding(.trailing, 4).accessibilityHidden(true)
      Track(model: model, time: p.time, duration: p.duration, range: p.range, notes: notes, held: $held)
        .frame(minWidth: 180, maxWidth: .infinity).frame(height: 28)
        .overlay(alignment: .topLeading) {
          if let h = held {
            Text(Store.timecode(h.time, places: places)).face(Tokens.counter).fixedSize().padding(.horizontal, 8).padding(.vertical, 4)
              .modifier(Floating(radius: Tokens.Radius.control, fill: Tokens.raised)).fixedSize().frame(width: 0).offset(x: h.x, y: -34).allowsHitTesting(false).accessibilityHidden(true)
          }
        }
      Text(Store.timecode(p.duration, places: places)).face(Tokens.counter).foregroundStyle(Tokens.subtle.color).frame(width: clock, alignment: .leading).padding(.leading, 4).accessibilityHidden(true)
      addNote
      speed
      sound
    }
    .padding(.horizontal, 8).frame(width: width, height: 36).floating()
    .accessibilityElement(children: .contain).accessibilityLabel("Playback")
  }

  private func icon(_ symbol: String, _ title: String, _ key: String, run: @escaping () -> Void) -> some View {
    Button(action: run) { Image(systemName: symbol).font(.system(size: 13)) }.buttonStyle(Quiet(square: true)).help("\(title) (\(key))").accessibilityLabel(title)
  }

  private var addNote: some View {
    Menu {
      if model.playback.range != nil {
        Button("Add note on range") { model.addScreenNote() }
        Button("Add note at \(Store.timecode(model.playback.time))") { model.addMomentNote() }
        Button("Clear range") { model.clearRange() }
      } else {
        Button("Add note at \(Store.timecode(model.playback.time))") { model.addScreenNote() }
        Button("Select range…") { model.closeEditor(); model.playback.selectHere() }
      }
      Button("Add note on whole clip") { model.addWholeNote() }
    } label: { Image(systemName: "plus.bubble").font(.system(size: 14)) }
      .menuStyle(.button).buttonStyle(Quiet(square: true)).menuIndicator(.hidden).fixedSize().help("Add a note about this moment, a range or the whole clip").accessibilityLabel("Add note")
  }

  private var speed: some View {
    let p = model.playback
    return Menu {
      SwiftUI.Picker("Speed", selection: Binding(get: { p.speed }, set: { p.set(speed: $0) })) { ForEach(Playback.speeds, id: \.self) { Text(Self.name($0)).tag($0) } }.pickerStyle(.inline).labelsHidden()
      Divider()
      Toggle(p.range == nil ? "Loop clip" : "Loop range", isOn: Binding(get: { p.looping }, set: { p.set(looping: $0) }))
    } label: {
      HStack(spacing: 3) {
        Text(Self.name(p.speed)).face(Tokens.counter)
        if p.looping { Image(systemName: "repeat").font(.system(size: 9, weight: .semibold)) }
      }.frame(minWidth: 40).foregroundStyle(p.looping ? Tokens.accent.color : Tokens.ink.color)
    }
    .menuStyle(.button).buttonStyle(Quiet(square: true)).menuIndicator(.hidden).fixedSize().help("Speed and loop").accessibilityLabel("Speed \(Self.name(p.speed))\(p.looping ? ", looping" : "")")
  }
  static func name(_ s: Double) -> String { "\(s == s.rounded() ? String(Int(s)) : String(s))×" }

  /// Only for clips that have any.
  @ViewBuilder private var sound: some View {
    let p = model.playback, symbol = Image(systemName: p.heard == nil ? "speaker.slash" : "speaker.wave.2").font(.system(size: 13))
    if model.panes.count > 1, !p.audible.isEmpty {
      Menu {
        SwiftUI.Picker("Sound", selection: Binding(get: { p.heard }, set: { p.hear($0) })) {
          Text("Muted").tag(String?.none)
          ForEach(p.audible, id: \.self) { id in Text(id == model.panes.first?.id ? "Before" : "After").tag(String?.some(id)) }
        }.pickerStyle(.inline).labelsHidden()
      } label: { symbol }
        .menuStyle(.button).buttonStyle(Quiet(square: true)).menuIndicator(.hidden).fixedSize().help("Choose which clip you hear").accessibilityLabel(p.heard == nil ? "Sound, muted" : "Sound on")
    } else if let only = p.audible.first {
      Button { p.hear(p.heard == nil ? only : nil) } label: { symbol }
        .buttonStyle(Quiet(square: true)).help(p.heard == nil ? "Turn sound on" : "Mute").accessibilityLabel(p.heard == nil ? "Turn sound on" : "Mute").accessibilityAddTraits(p.heard == nil ? [] : .isSelected)
    }
  }

  private var notes: [Note] {
    let ids = Set(model.panes.map(\.id))
    return (model.ws?.notes ?? []).filter { $0.time != nil && $0.status != .closed && $0.captureId.map(ids.contains) ?? false }
  }
}

/// The track. Drag to scrub, Shift-drag to pick a stretch, drag its ends to adjust, click a dot or a line to open its note.
struct Track: NSViewRepresentable {
  struct Held: Equatable { var time: Double; var x: CGFloat }
  let model: AppModel
  var time: Double, duration: Double, range: ClosedRange<Double>?, notes: [Note]
  @Binding var held: Held?

  func makeNSView(context: Context) -> TrackView { TrackView(model) }
  func updateNSView(_ v: TrackView, context: Context) {
    v.hold = { held = $0 }
    if (v.time, v.duration, v.range, v.notes) != (time, duration, range, notes) {
      (v.time, v.duration, v.range, v.notes) = (time, duration, range, notes)
      v.changed()
    }
  }
}

final class TrackView: NSView {
  let model: AppModel
  var time = 0.0, duration = 0.0, range: ClosedRange<Double>?, notes: [Note] = []
  var hold: (Track.Held?) -> Void = { _ in }
  private enum Drag { case none, scrub, select(from: Double), end(first: Bool, fixed: Double) }
  private var drag = Drag.none
  private let middle: CGFloat = 14
  private lazy var ends = [TrackEnd(self, first: true), TrackEnd(self, first: false)]

  init(_ m: AppModel) {
    model = m
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.slider)
    setAccessibilityLabel("Timeline")
  }
  required init?(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  private func x(_ t: Double) -> CGFloat { duration > 0 ? bounds.width * CGFloat(t / duration) : 0 }
  private func t(_ x: CGFloat) -> Double { duration * Double(min(max(x / max(bounds.width, 1), 0), 1)) }

  /// Where a note sits above the track: a dot, or a line as long as its stretch.
  private func mark(_ n: Note) -> CGRect {
    let a = x(n.time ?? 0)
    guard let u = n.until else { return CGRect(x: a - 3, y: 1, width: 6, height: 6) }
    return CGRect(x: a, y: 2.5, width: max(6, x(u) - a), height: 3)
  }
  private func hit(_ p: CGPoint) -> [Note] {
    p.y > 9 ? [] : notes.filter { n in
      let r = mark(n)
      return r.insetBy(dx: min(-4, (r.width - 14) / 2), dy: 0).minX <= p.x && p.x <= r.insetBy(dx: min(-4, (r.width - 14) / 2), dy: 0).maxX
    }
  }
  /// The end of the selection under the pointer. The nearer one, when they are close together.
  private func end(at p: CGPoint) -> Bool? {
    guard let r = range else { return nil }
    let a = abs(p.x - x(r.lowerBound)), b = abs(p.x - x(r.upperBound))
    return min(a, b) > 8 ? nil : a == b ? p.x < x(r.lowerBound) : a < b
  }

  func changed() {
    needsDisplay = true
    removeAllToolTips()
    for n in notes { addToolTip(mark(n).insetBy(dx: -4, dy: -2), owner: "\(model.scope(of: n) ?? "")\n\(n.body.isEmpty ? "Marked area" : Store.plain(n.body))" as NSString, userData: nil) }
    window?.invalidateCursorRects(for: self)
  }
  override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); changed() }
  override func resetCursorRects() {
    guard let r = range else { return }
    for t in [r.lowerBound, r.upperBound] { addCursorRect(CGRect(x: x(t) - 8, y: 0, width: 16, height: 28), cursor: .resizeLeftRight) }
  }

  override func draw(_ dirty: NSRect) {
    func fill(_ r: CGRect, _ c: NSColor, _ radius: CGFloat) { c.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() }
    let w = bounds.width, now = x(time)
    if let r = range {
      let a = x(r.lowerBound), b = x(r.upperBound)
      fill(CGRect(x: a, y: middle - 3, width: b - a, height: 6), Tokens.tint.ns, 0)
    }
    fill(CGRect(x: 0, y: middle - 2, width: w, height: 4), Tokens.line.ns, 2)
    if let r = range {
      // The band stays readable under the part that already played.
      let a = x(r.lowerBound), b = x(r.upperBound)
      fill(CGRect(x: a, y: middle - 3, width: b - a, height: 6), Tokens.tint.ns, 0)
      fill(CGRect(x: a, y: middle - 3, width: b - a, height: 1), Tokens.accent.ns, 0)
      fill(CGRect(x: a, y: middle + 2, width: b - a, height: 1), Tokens.accent.ns, 0)
      fill(CGRect(x: 0, y: middle - 2, width: min(now, a), height: 4), Tokens.ink.ns, 2)
    } else {
      fill(CGRect(x: 0, y: middle - 2, width: now, height: 4), Tokens.ink.ns, 2)
    }
    for n in notes { fill(mark(n), n.status == .resolved ? Tokens.pending.ns : Tokens.accent.ns, n.until == nil ? 3 : 1.5) }
    fill(CGRect(x: now - 7, y: middle - 7, width: 14, height: 14), Tokens.ink.ns, 7)
    if let r = range { for t in [r.lowerBound, r.upperBound] { fill(CGRect(x: x(t) - 1.5, y: middle - 8, width: 3, height: 16), Tokens.accent.ns, 1.5) } }
  }
  /// The thumb and the handles stick out at both ends.
  override var clipsToBounds: Bool { get { false } set {} }

  override func mouseDown(with e: NSEvent) {
    // A note that was just opened brings its stretch, and SwiftUI passes that on a moment later.
    if range != model.playback.range { range = model.playback.range; changed() }
    let p = convert(e.locationInWindow, from: nil), on = hit(p)
    if on.count == 1 { return open(on[0]) }
    if on.count > 1 {
      let m = NSMenu()
      for n in on.sorted(by: { ($0.time ?? 0, $0.createdAt) < ($1.time ?? 0, $1.createdAt) }) { m.addItem(BlockItem("#\(n.id.dropFirst())  \(model.scope(of: n) ?? "")") { [weak self] in self?.open(n) }) }
      m.popUp(positioning: nil, at: CGPoint(x: p.x, y: 10), in: self)
      return
    }
    if e.modifierFlags.contains(.shift) {
      model.closeEditor()
      model.releaseRange()
      model.playback.pause()
      drag = .select(from: t(p.x))
    } else if let first = end(at: p), let r = range {
      model.playback.pause()
      drag = .end(first: first, fixed: first ? r.upperBound : r.lowerBound)
      move(first ? r.lowerBound : r.upperBound)
    } else {
      model.closeEditor()
      if let r = model.playback.range, !r.contains(t(p.x)) { model.clearRange() }
      drag = .scrub
      model.playback.seek(t(p.x))
    }
  }
  override func mouseDragged(with e: NSEvent) {
    let now = t(convert(e.locationInWindow, from: nil).x)
    switch drag {
    case .none: break
    case .scrub: model.playback.seek(now)
    case .select, .end: move(now)
    }
  }
  private func move(_ to: Double) {
    let fixed: Double, shown: Double
    switch drag {
    case .select(let f): (fixed, shown) = (f, min(max(0, to), duration))
    case .end(let first, let f): (fixed, shown) = (f, model.allowed(first, min(max(0, to), duration)))
    default: return
    }
    model.playback.select(fixed, shown)
    model.playback.seek(shown)
    hold(.init(time: shown, x: x(shown)))
  }
  override func mouseUp(with e: NSEvent) {
    let was = drag
    drag = .none
    hold(nil)
    switch was {
    case .select(let from):
      // A Shift-click without a drag picks nothing.
      if abs(x(from) - convert(e.locationInWindow, from: nil).x) < 3 { model.clearRange() } else if let r = model.playback.range { model.playback.seek(r.lowerBound) }
    case .end: model.saveRange()
    default: break
    }
  }
  private func open(_ n: Note) { model.playback.pause(); model.select(note: n.id); model.edit(note: n.id) }

  // MARK: accessibility

  override func accessibilityValue() -> Any? { "\(Store.timecode(time)) of \(Store.timecode(duration))" }
  override func accessibilityPerformIncrement() -> Bool { model.playback.step(1); return true }
  override func accessibilityPerformDecrement() -> Bool { model.playback.step(-1); return true }
  override func accessibilityChildren() -> [Any]? { range == nil ? [] : ends }

  fileprivate func at(_ first: Bool) -> Double { (first ? range?.lowerBound : range?.upperBound) ?? 0 }
  fileprivate func nudge(_ first: Bool, _ by: Int) {
    guard let r = range else { return }
    let to = model.allowed(first, model.playback.frame(by, from: at(first)))
    model.playback.select(first ? r.upperBound : r.lowerBound, to)
    model.playback.seek(to)
    model.saveRange()
  }
  fileprivate func place(_ first: Bool) -> NSRect {
    window?.convertToScreen(convert(CGRect(x: x(at(first)) - 8, y: 0, width: 16, height: 28), to: nil)) ?? .zero
  }
}

private final class TrackEnd: NSAccessibilityElement {
  private weak var line: TrackView?
  private let first: Bool
  init(_ l: TrackView, first: Bool) {
    (line, self.first) = (l, first)
    super.init()
    setAccessibilityParent(l)
    setAccessibilityRole(.slider)
    setAccessibilityLabel(first ? "Range start" : "Range end")
  }
  override func accessibilityValue() -> Any? { MainActor.assumeIsolated { line.map { Store.timecode($0.at(first), places: $0.model.playback.fine ? 3 : 2) } } }
  override func accessibilityFrame() -> NSRect { MainActor.assumeIsolated { line?.place(first) ?? .zero } }
  override func accessibilityPerformIncrement() -> Bool { MainActor.assumeIsolated { line?.nudge(first, 1) }; return true }
  override func accessibilityPerformDecrement() -> Bool { MainActor.assumeIsolated { line?.nudge(first, -1) }; return true }
}
