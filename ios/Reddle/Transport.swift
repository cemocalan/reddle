import ReddleCore
import ReddleLink
import SwiftUI

/// Play, scrub and pick a stretch of a recording.
struct Transport: View {
  let stage: Stage
  /// One row, for a phone on its side.
  var slim: Bool
  private var p: Playback { stage.playback }

  var body: some View {
    VStack(spacing: 0) {
      if let r = p.range, !slim { stretch(r) }
      if slim {
        HStack(spacing: 4) { back; play; next; time(p.time); Rail(stage: stage); options }.padding(.horizontal, 8).frame(height: 52)
      } else {
        HStack(spacing: 8) { time(p.time); Rail(stage: stage); time(p.duration, whole: true) }.padding(.horizontal, 12).frame(height: 48)
        HStack(spacing: 0) {
          Group {
            back; play; next; speed
            if !p.audible.isEmpty { sound }
            if !stage.fixing, !stage.comparing { note }
          }.frame(maxWidth: .infinity)
        }.frame(height: 48)
      }
    }
    .buttonStyle(.symbol(44)).solid(16).disabled(p.duration == 0)
  }

  private var back: some View { Button { p.step(-1) } label: { Label("Previous frame", systemImage: "backward.frame") }.disabled(p.time <= 0) }
  private var next: some View { Button { p.step(1) } label: { Label("Next frame", systemImage: "forward.frame") }.disabled(p.time >= p.duration) }
  private var play: some View { Button { p.toggle() } label: { Label(p.playing ? "Pause" : "Play", systemImage: p.playing ? "pause.fill" : "play.fill") } }
  private var note: some View {
    Menu { noteItems } label: { Label("Video note", systemImage: "plus.bubble") }.menuLook()
  }
  @ViewBuilder private var noteItems: some View {
    if p.range == nil {
      Button("Add note at \(Store.timecode(p.time))") { stage.addScreenNote() }
      Button("Select range\u{2026}") { p.selectHere() }
    } else {
      Button("Add note on range") { stage.addScreenNote() }
      Button("Clear range") { p.select(nil); stage.rangeNote = nil }
    }
    Button("Add note on whole clip") { stage.addScreenNote(whole: true) }
  }
  private var speed: some View {
    Menu { speeds } label: {
      HStack(spacing: 2) {
        Text(Transport.name(p.speed)).font(Tokens.control.font).monospacedDigit()
        if p.looping { Image(systemName: "repeat").font(.system(size: 11, weight: .bold)).foregroundStyle(Tokens.accent.color) }
      }.foregroundStyle(Tokens.ink.color).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
    }.menuLook().accessibilityLabel("Playback speed, \(Transport.name(p.speed))")
  }
  @ViewBuilder private var speeds: some View {
    Picker("Playback speed", selection: Binding { p.speed } set: { p.set(speed: $0) }) { ForEach(Playback.speeds, id: \.self) { Text(Transport.name($0)) } }.pickerStyle(.inline).labelsHidden()
    Toggle(p.range == nil ? "Loop clip" : "Loop range", systemImage: "repeat", isOn: Binding { p.looping } set: { p.set(looping: $0) })
  }
  @ViewBuilder private var sound: some View {
    if p.audible.count > 1, let pair = stage.pair {
      Menu {
        Picker("Sound", selection: Binding { p.heard } set: { p.hear($0) }) { Text("Muted").tag(String?.none); Text("Before").tag(Optional(pair.before.id)); Text("After").tag(Optional(pair.after.id)) }.pickerStyle(.inline)
      } label: { Label("Sound", systemImage: p.heard == nil ? "speaker.slash.fill" : "speaker.wave.2.fill") }
    } else {
      Button { p.hear(p.heard == nil ? p.audible.last : nil) } label: { Label(p.heard == nil ? "Unmute" : "Mute", systemImage: p.heard == nil ? "speaker.slash.fill" : "speaker.wave.2.fill") }
    }
  }
  private var options: some View {
    Menu {
      if !stage.fixing, !stage.comparing { noteItems }
      speeds
      if let first = p.audible.last { Toggle("Sound", isOn: Binding { p.heard != nil } set: { p.hear($0 ? first : nil) }) }
    } label: { Label("Video options", systemImage: "ellipsis") }.menuLook()
  }

  private func stretch(_ r: ClosedRange<Double>) -> some View {
    let t = Store.timecodes([r.lowerBound, r.upperBound])
    return HStack(spacing: 8) {
      Button("Start \(t[0])") { p.seek(r.lowerBound) }
      Button("End \(t[1])") { p.seek(r.upperBound) }
      Spacer(minLength: 0)
      Button { p.select(nil); stage.rangeNote = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.accessibilityLabel("Clear range")
    }.font(Tokens.counter.font).buttonStyle(.plain).foregroundStyle(Tokens.ink.color).padding(.leading, 12).frame(height: 44)
  }

  private func time(_ t: Double, whole: Bool = false) -> some View {
    Text(Store.timecode(t, places: p.playing && !whole ? 1 : p.fine ? 3 : 2)).font(Tokens.counter.font).foregroundStyle(Tokens.subtle.color).fixedSize()
  }
  static func name(_ s: Double) -> String { "\(s.formatted())\u{00D7}" }
}

/// The timeline: where the playhead is, where the notes are, and the picked stretch.
private struct Rail: View {
  let stage: Stage
  @State private var drag: Grip?
  private enum Grip { case head, start, end, undecided }
  private var p: Playback { stage.playback }

  var body: some View {
    GeometryReader { g in
      let w = g.size.width, y = g.size.height / 2, x = { (t: Double) in p.duration > 0 ? CGFloat(t / p.duration) * w : 0 }
      ZStack(alignment: .topLeading) {
        Capsule().fill(Tokens.line.color).frame(width: w, height: 4).position(x: w / 2, y: y)
        if let r = p.range {
          Rectangle().fill(Tokens.tint.color).frame(width: max(2, x(r.upperBound) - x(r.lowerBound)), height: 6).position(x: (x(r.lowerBound) + x(r.upperBound)) / 2, y: y)
          ForEach([r.lowerBound, r.upperBound], id: \.self) { t in Capsule().fill(Tokens.accent.color).frame(width: 3, height: 16).position(x: x(t), y: y) }
        } else { Capsule().fill(Tokens.ink.color).frame(width: max(4, x(p.time)), height: 4).position(x: max(4, x(p.time)) / 2, y: y) }
        ForEach(notes) { n in
          let c = n.status == .resolved ? Tokens.pending.color : Tokens.accent.color
          if let u = n.until { Capsule().fill(c).frame(width: max(6, x(u) - x(n.time ?? 0)), height: 3).position(x: (x(n.time ?? 0) + x(u)) / 2, y: y - 12) } else { Circle().fill(c).frame(width: 6, height: 6).position(x: x(n.time ?? 0), y: y - 12) }
        }
        Circle().fill(Tokens.raised.color).shadow(color: .black.opacity(0.25), radius: 2, y: 1).overlay { Circle().strokeBorder(Tokens.line.color, lineWidth: 1 / 3) }.frame(width: 14, height: 14).position(x: x(p.time), y: y)
      }
      .contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { v in
            let t = Double(min(max(v.location.x, 0), w) / max(1, w)) * p.duration
            if drag == nil {
              drag = .undecided
              if let r = p.range {
                let a = abs(x(r.lowerBound) - v.startLocation.x), b = abs(x(r.upperBound) - v.startLocation.x)
                if min(a, b) < 22 { drag = a < b ? .start : .end }
              }
            }
            guard abs(v.translation.width) >= 4 || drag == .head else { return }
            switch drag {
            case .start: if let r = p.range { p.select(min(t, r.upperBound - 0.001), r.upperBound); p.seek(p.range?.lowerBound ?? t) }
            case .end: if let r = p.range { p.select(r.lowerBound, max(t, r.lowerBound + 0.001)); p.seek(p.range?.upperBound ?? t) }
            default: drag = .head; p.seek(t)
            }
          }
          .onEnded { v in
            if drag == .undecided { tap(v.location, x, y, w) }
            if drag == .start || drag == .end, let id = stage.rangeNote, let r = p.range { stage.review.set(from: r.lowerBound, to: r.upperBound, on: id) }
            drag = nil
          })
    }
    .frame(minWidth: 60).frame(height: 44).padding(.horizontal, 7)  // half the thumb
    .accessibilityElement().accessibilityLabel("Position").accessibilityValue("\(Store.timecode(p.time)) of \(Store.timecode(p.duration))")
    .accessibilityAdjustableAction { p.step($0 == .increment ? 1 : -1) }
    .accessibilityAction(named: "Next note") { if let n = notes.first(where: { ($0.time ?? 0) > p.time + 0.02 }) { p.seek(n.shownAt ?? 0) } }
    .accessibilityAction(named: "Previous note") { if let n = notes.last(where: { ($0.time ?? 0) < p.time - 0.02 }) { p.seek(n.shownAt ?? 0) } }
  }
  private var notes: [Note] {
    // The marks of a fix only show around their moment, so the timeline says where that is.
    if stage.fixing { return stage.review.fix.map { [$0] }?.filter { n in n.time != nil && (stage.pair?.before.id ?? stage.shown?.id) == n.captureId } ?? [] }
    guard let c = stage.shown else { return [] }
    return (stage.review.ws?.notes ?? []).filter { $0.captureId == c.id && $0.time != nil && $0.status != .closed }.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
  }
  /// The thumb wins over a note close to it, and a note over the bare track.
  private func tap(_ at: CGPoint, _ x: (Double) -> CGFloat, _ y: CGFloat, _ w: CGFloat) {
    let near = notes.filter { n in n.until.map { at.x > x(n.time ?? 0) - 12 && at.x < x($0) + 12 } ?? (abs(x(n.time ?? 0) - at.x) < 22) }
    if at.y < y + 6 || near.count == 1, !near.isEmpty, abs(x(p.time) - at.x) > 10 || at.y < y - 4 {
      if near.count > 1 { stage.sheet = .pile(near.map(\.id)) } else {
        let n = near[0]
        p.seek(n.shownAt ?? 0)
        if stage.fixing { return }
        stage.review.selected = n.id
        (stage.halfSheet, stage.sheet) = (true, .note(n.id))
      }
    } else if abs(x(p.time) - at.x) > 10 { p.seek(Double(min(max(at.x, 0), w) / max(1, w)) * p.duration) }
  }
}
