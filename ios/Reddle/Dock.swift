import ReddleCore
import ReddleLink
import SwiftUI

// MARK: header

struct Header: View {
  let stage: Stage
  @Environment(\.dynamicTypeSize) private var size
  private var review: Review { stage.review }
  var body: some View {
    let big = size >= .accessibility1
    Group {
      if stage.fixing {
        HStack(spacing: big ? 0 : 8) {
          Button { stage.endFixes() } label: { Label("Close review", systemImage: "xmark") }.buttonStyle(.symbol(44)).glassEffect(.regular.interactive(), in: .circle)
          if big { FixStep(stage: stage, by: -1) }
          Spacer(minLength: 0)
          VStack(spacing: 1) {
            if let r = review.run, !r.finished {
              FirstLine(stage: stage) { Text("Fix \(r.at + 1) of \(r.ids.count)") }.face(Tokens.caption)
              Text(review.fix.flatMap { review.ws?.heading(of: $0) } ?? "").face(Tokens.title).foregroundStyle(Tokens.ink.color).lineLimit(1).truncationMode(.middle)
            } else {
              if review.message != nil { FirstLine(stage: stage) { Text("") }.face(Tokens.caption) }
              Text("Fixes").face(Tokens.title).foregroundStyle(Tokens.ink.color)
            }
          }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
          Spacer(minLength: 0)
          if big { FixStep(stage: stage, by: 1) }
          HStack(spacing: 0) {
            WayBack(stage: stage)
            FixMenu(stage: stage) { Label("More", systemImage: "ellipsis") }.buttonStyle(.symbol(44))
          }.glassEffect(.regular.interactive(), in: .capsule)
        }.padding(.horizontal, 12)
      } else if stage.hand != .look {
        MarkHeader(stage: stage)
      } else if stage.comparing {
        HStack {
          Text("Compare").font(Tokens.title.font).foregroundStyle(Tokens.ink.color).accessibilityAddTraits(.isHeader)
          Spacer()
          Button("Done") { stage.comparing = false }.buttonStyle(.quiet)
        }.padding(.horizontal, 16)
      } else {
        HStack(spacing: 8) {
          Button { stage.sheet = .projects } label: { Place(stage: stage) }.buttonStyle(.plain)
          Spacer(minLength: 0)
          HStack(spacing: 0) {
            WayBack(stage: stage)
            MapButton(stage: stage).buttonStyle(.symbol(44))
            MoreMenu(stage: stage) { Label("More", systemImage: "ellipsis") }.buttonStyle(.symbol(44))
          }.padding(.horizontal, 2).glassEffect(.regular.interactive(), in: .capsule)
        }.padding(.leading, 16).padding(.trailing, 12)
      }
    }
    .frame(maxHeight: .infinity).dynamicTypeSize(...DynamicTypeSize.accessibility1)
    .animation(Tokens.step.animation, value: review.message)
  }
}

/// What just happened, for a few seconds in place of a line that can wait. It never covers the capture, where the next thing to look at may be.
private struct FirstLine<L: View>: View {
  let stage: Stage
  @ViewBuilder var usual: () -> L
  var body: some View {
    if let m = stage.review.message { Text(m.text).foregroundStyle(Tokens.ink.color).lineLimit(1).transition(.opacity) } else { usual().foregroundStyle(Tokens.subtle.color).transition(.opacity) }
  }
}
/// The way back from what just happened, or on to what comes next.
private struct WayBack: View {
  let stage: Stage
  var body: some View {
    if let a = stage.review.message?.action {
      Button(a.rawValue) { stage.act(a) }.buttonStyle(.quiet).lineLimit(1).fixedSize().padding(.leading, 14).padding(.trailing, 2).transition(.opacity)
    }
  }
}
/// The same for a phone on its side, at the foot of a rail.
struct SideMessage: View {
  let stage: Stage
  var body: some View {
    Group {
      if let m = stage.review.message {
        VStack(spacing: 0) {
          Text(m.text).font(Tokens.caption.font).foregroundStyle(Tokens.ink.color).multilineTextAlignment(.center).lineLimit(m.action == nil ? 4 : 2).minimumScaleFactor(0.8)
          // A word, as the arrow for undo would be the same as the one for Reopen above it.
          if let a = m.action { Button(a.short) { stage.act(a) }.buttonStyle(.quiet).lineLimit(1).minimumScaleFactor(0.7).accessibilityLabel(a.rawValue) }
        }.frame(width: 56).modifier(OverMap(on: stage.review.onMap && !stage.fixing, width: 56)).transition(.opacity)
      }
    }.animation(Tokens.step.animation, value: stage.review.message)
  }
}
extension Review.Message.Action {
  var short: String { switch self { case .undo: rawValue; case .next: "Next"; case .fixes: "Review" } }
}

/// Which project, version and screen this is.
private struct Place: View {
  let stage: Stage
  var body: some View {
    let ws = stage.review.ws, s = stage.review.screen, flow = ws?.flow(of: s)?.name
    VStack(alignment: .leading, spacing: 1) {
      FirstLine(stage: stage) {
        HStack(spacing: 6) {
          Text("\(ws?.project.name ?? "") \(ws?.version.name ?? "")").lineLimit(1).truncationMode(.middle).layoutPriority(1)
          if let r = where_ { Text("\u{00B7}").layoutPriority(1); if stage.desk.isAway { Image(systemName: "icloud.slash").font(.system(size: 11)) }; Text(r).lineLimit(1).truncationMode(.middle) }
          Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
        }
      }.face(Tokens.label)
      if stage.review.onMap { Text("Map").face(Tokens.title).foregroundStyle(Tokens.ink.color) } else if let s {
        ViewThatFits(in: .horizontal) {
          if let flow { title(flow, s).fixedSize() }
          title(nil, s)
        }
      }
    }
    .frame(minHeight: 44).contentShape(.rect)
    .accessibilityElement(children: .ignore).accessibilityLabel("Switch project or version").accessibilityAddTraits(.isButton)
    .accessibilityValue([ws.map { "\($0.project.name) \($0.version.name)" }, stage.place(full: true), stage.review.onMap ? "Map" : s.map { [flow, $0.fullTitle].compactMap { $0 }.joined(separator: ", ") }, stage.desk.isAway ? "Offline" : nil].compactMap { $0 }.joined(separator: ", "))
  }
  private var where_: String? { stage.desk.isAway ? "Offline" + (stage.desk.unsent > 0 ? " \u{00B7} \(stage.desk.unsent) waiting" : "") : stage.place(full: false) }
  private func title(_ flow: String?, _ s: Screen) -> some View {
    HStack(spacing: 0) {
      if let flow { Text("\(flow) / ").face(Tokens.body).foregroundStyle(Tokens.subtle.color) }
      Text(s.title).face(Tokens.title).foregroundStyle(Tokens.ink.color).truncationMode(.middle)
      if !s.state.isEmpty { Text(", \(s.state)").face(Tokens.title).foregroundStyle(Tokens.ink.color).layoutPriority(1).frame(maxWidth: 96, alignment: .leading).fixedSize() }
    }.lineLimit(1)
  }
}
extension Stage {
  /// The branch, or whatever else tells this version apart.
  func place(full: Bool) -> String? {
    guard let ws = review.ws else { return nil }
    return ws.version.placeLabel(among: desk.library?.first { $0.id == ws.project.id }?.versions.map(\.version) ?? [ws.version], full: full)
  }
}
extension Desk { var isAway: Bool { if case .away = reach { true } else { false } } }

private struct MapButton: View {
  let stage: Stage
  var body: some View {
    let map = stage.review.onMap
    Button { stage.show(map: !map) } label: { Label(map ? "Screen" : "Map", systemImage: map ? "rectangle" : "arrow.triangle.branch") }
      .disabled(map && stage.review.reviewable.isEmpty).symbolHint(map ? "Screen" : "Map", map ? "rectangle" : "arrow.triangle.branch")
  }
}

private struct MoreMenu<L: View>: View {
  let stage: Stage
  @ViewBuilder var label: () -> L
  var body: some View {
    let review = stage.review, map = review.onMap
    Menu {
      if map {
        Button("Add flow note", systemImage: "arrow.triangle.branch") { stage.sheet = .pick(.flow) }.disabled(review.ws?.flows.isEmpty != false)
        Button("Add link note", systemImage: "link") { stage.sheet = .pick(.link) }.disabled(review.ws?.links.isEmpty != false)
        Button("Zoom in", systemImage: "plus.magnifyingglass") { stage.scene?.map.zoom(by: 1.25) }
        Button("Zoom out", systemImage: "minus.magnifyingglass") { stage.scene?.map.zoom(by: 0.8) }
      } else {
        Button("Add screen note", systemImage: "plus.bubble") { stage.addScreenNote() }.disabled(review.screen == nil)
        Button(stage.marksHidden ? "Show marks" : "Hide marks", systemImage: stage.marksHidden ? "eye.slash" : "eye") { stage.marksHidden.toggle() }
        if review.isEarlier { Button("Show latest", systemImage: "clock.arrow.circlepath") { review.showLatest() } }
        if (review.screen?.captures.count ?? 0) > 1 { Button("Compare", systemImage: "rectangle.split.2x1") { review.showLatest(); stage.comparing = true } }
        Button("Fit", systemImage: "arrow.down.right.and.arrow.up.left") { stage.scene?.canvas.fitWhole() }
        Button("Fit width", systemImage: "arrow.left.and.right") { stage.scene?.canvas.fitWidth() }
        Button("Actual size", systemImage: "1.magnifyingglass") { stage.scene?.canvas.actualSize() }
      }
      Divider()
      Button("Undo", systemImage: "arrow.uturn.backward") { stage.undo() }.disabled(!review.canUndo)
      Button("Redo", systemImage: "arrow.uturn.forward") { stage.redo() }.disabled(!review.canRedo)
      Button("Hand off", systemImage: "square.and.arrow.up") { stage.sheet = .handOff }
      DownloadButton(stage: stage)
      Button("Connection", systemImage: stage.desk.isAway ? "icloud.slash" : "network") { stage.sheet = .connection }
      if !stage.desk.refusals.isEmpty { Button("\(Say.count(stage.desk.refusals.count, "change")) not saved", systemImage: "exclamationmark.triangle") { stage.sheet = .connection } }
    } label: {
      label().overlay(alignment: .topTrailing) { if !stage.desk.refusals.isEmpty { Circle().fill(Tokens.accent.color).frame(width: 7, height: 7).offset(x: -9, y: 9) } }
    }.menuLook().symbolHint("More", "ellipsis")
  }
}

private struct DownloadButton: View {
  let stage: Stage
  var body: some View {
    if let ws = stage.review.ws {
      switch stage.desk.downloadState(for: ws) {
      case .none:
        EmptyView()
      case .downloading(let done, let total):
        Button {
          stage.desk.files.pause()
          stage.review.say("Download paused")
        } label: {
          Text("Pause download")
          Text("\(done) of \(total) downloaded")
          Image(systemName: "pause.circle")
        }
      case .paused(let done, let total, let problem):
        Button {
          _ = stage.startDownload(ws)
          stage.review.say("Download resumed")
        } label: {
          Text("Resume download")
          Text(problem ?? "\(done) of \(total) downloaded")
          Image(systemName: "arrow.down.circle")
        }.disabled(stage.desk.reach != .live)
      case .downloaded:
        Button("Downloaded", systemImage: "checkmark.circle") {}.disabled(true)
      case .updateAvailable(let count, _):
        Button { stage.sheet = .download } label: {
          Text("Update download")
          Text(Say.count(count, "new capture"))
          Image(systemName: "arrow.down.circle")
        }
      case .notDownloaded:
        Button("Download this version", systemImage: "arrow.down.circle") { stage.sheet = .download }
      }
    }
    Button("Manage downloads", systemImage: "internaldrive") { stage.sheet = .downloads }
  }
}

// MARK: dock

struct Dock: View {
  let stage: Stage
  var body: some View {
    if stage.fixing { FixDock(stage: stage) } else if stage.hand != .look { Palette(stage: stage, vertical: false) } else if stage.comparing { Color.clear } else if stage.review.onMap { MapDock(stage: stage) } else { ScreenDock(stage: stage) }
  }
}

private struct ScreenDock: View {
  let stage: Stage
  var body: some View {
    let single = stage.review.reviewable.count < 2
    HStack(spacing: 8) {
      HStack(spacing: 0) {
        NotesButton(stage: stage)
        MarkButton(stage: stage)
      }.buttonStyle(.symbol).glassEffect(.regular.interactive(), in: .capsule)
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        if !single { Button { stage.step(-1) } label: { Label("Previous screen", systemImage: "chevron.left") }.buttonStyle(StepButton()).disabled(stage.review.neighbour(-1) == nil) }
        Button { stage.sheet = .screens } label: { Counter(stage: stage, vertical: false) }.buttonStyle(.plain).frame(maxWidth: .infinity)
        if !single { Button { stage.step(1) } label: { Label("Next screen", systemImage: "chevron.right") }.buttonStyle(StepButton()).disabled(stage.review.neighbour(1) == nil) }
      }.frame(maxWidth: single ? 112 : 208).frame(height: 48).solid()
      Spacer(minLength: 0)
      VerdictMenu(stage: stage).buttonStyle(.symbol).glassEffect(.regular.interactive(), in: .circle)
    }
  }
}
private struct StepButton: ButtonStyle {
  @Environment(\.isEnabled) private var on
  func makeBody(configuration c: Configuration) -> some View {
    c.label.labelStyle(.iconOnly).font(.system(size: 16, weight: .medium)).foregroundStyle(on ? Tokens.ink.color : Tokens.muted.color.opacity(0.5))
      .frame(width: 44, height: 48).opacity(c.isPressed ? 0.4 : 1).contentShape(.rect)
  }
}

private struct NotesButton: View {
  let stage: Stage
  var body: some View {
    let n = stage.review.fixCount
    Button { stage.halfSheet = false; stage.sheet = .notes(scope: nil) } label: {
      Label("Notes", systemImage: "text.bubble")
    }
    .overlay(alignment: .topTrailing) { if n > 0 { Circle().fill(Tokens.pending.color).frame(width: 7, height: 7).offset(x: -9, y: 9).allowsHitTesting(false) } }
    .accessibilityLabel(n > 0 ? "Notes, \(Say.count(n, "fix")) to review" : "Notes").symbolHint("Notes", "text.bubble")
  }
}
private struct MarkButton: View {
  let stage: Stage
  var body: some View {
    Button { stage.startMarking() } label: { Label("Mark", systemImage: "pencil.tip") }.disabled(!stage.canJudge).symbolHint("Mark", "pencil.tip")
  }
}

private struct VerdictMenu: View {
  let stage: Stage
  var body: some View {
    let s = stage.review.screen, v = s?.verdict ?? .unreviewed
    Menu {
      Section(s?.fullTitle ?? "") {
        ForEach([(Verdict.good, "Looks good"), (.needsWork, "Mark as needs work"), (.unreviewed, "Mark as not reviewed")], id: \.0) { x, name in
          Button { stage.judge(x) } label: { Label(name, systemImage: x == v ? "checkmark" : x.symbol) }.disabled(x == v || x == .good && !stage.canJudge)
        }
      }
    } label: { Label("Verdict, \(v.title)", systemImage: v.symbol).foregroundStyle(v == .unreviewed ? Tokens.ink.color : v.colour) }
      .menuLook().disabled(s == nil).symbolHint(v.title, v.symbol)
  }
}

/// How far along the review is.
struct Counter: View {
  let stage: Stage
  var vertical: Bool
  @Environment(\.dynamicTypeSize) private var size
  var body: some View {
    let all = stage.review.reviewable, i = stage.review.index ?? 0
    VStack(spacing: 5) {
      if size >= .accessibility1 { Image(systemName: "list.bullet").font(.system(size: 18)).accessibilityHidden(true) } else {
        ViewThatFits(in: .horizontal) { Text(vertical ? "\(i + 1)/\(all.count)" : "\(i + 1) of \(all.count)"); Text("\(i + 1)/\(all.count)") }.font(Tokens.counter.font)
      }
      Strip(standings: all.map { stage.review.ws?.standing($0) ?? .unreviewed }, at: i).frame(width: vertical ? 44 : 88, height: 9).padding(.vertical, -2)
    }
    .foregroundStyle(Tokens.ink.color).frame(maxWidth: .infinity, minHeight: 48).contentShape(.rect)
    .accessibilityElement(children: .ignore).accessibilityLabel("Choose screen").accessibilityAddTraits(.isButton)
    .accessibilityValue("\(i + 1) of \(all.count). \(all.filter { $0.verdict != .unreviewed }.count) of \(all.count) reviewed, \(all.filter { $0.verdict == .needsWork }.count) need work, \(all.filter { $0.verdict == .unreviewed }.count) left")
    .symbolHint("Screens, \(i + 1) of \(all.count)", "list.bullet")
  }
}

/// One segment per screen, or shares of them when there are too many.
struct Strip: View {
  var standings: [Standing]
  var at: Int
  var body: some View {
    Canvas { g, whole in
      // The outline of the first and the last needs some room beside them.
      g.translateBy(x: 3, y: 0)
      let z = CGSize(width: whole.width - 6, height: whole.height), n = standings.count, tall: CGFloat = 4, y = (z.height - tall) / 2
      guard n > 0 else { return }
      func bar(_ r: CGRect, _ c: Color) { g.fill(Path(roundedRect: r, cornerRadius: min(2, r.width / 2)), with: .color(c)) }
      let w = (z.width - 3 * CGFloat(n - 1)) / CGFloat(n)
      if n <= 16, w >= 2 {
        for (i, s) in standings.enumerated() {
          let r = CGRect(x: CGFloat(i) * (w + 3), y: y, width: w, height: tall)
          bar(r, s.colour)
          if i == at { g.stroke(Path(roundedRect: r.insetBy(dx: -2, dy: -2), cornerRadius: 4), with: .color(Tokens.ink.color), lineWidth: 1) }
        }
      } else {
        let bins = min(50, n), w = z.width / CGFloat(bins)
        for b in 0..<bins {
          let mine = standings.indices.filter { $0 * bins / n == b }.map { standings[$0] }, r = CGRect(x: CGFloat(b) * w, y: y, width: w, height: tall)
          if mine.contains(.fix) { g.fill(Path(r), with: .color(Standing.fix.colour)) } else if mine.contains(.needsWork) { g.fill(Path(r), with: .color(Standing.needsWork.colour)) } else {
            let k = CGFloat(mine.filter { $0 == .good }.count) / CGFloat(max(1, mine.count))
            g.fill(Path(r), with: .color(Standing.unreviewed.colour))
            g.fill(Path(CGRect(x: r.minX, y: y, width: w * k, height: tall)), with: .color(Standing.good.colour))
          }
        }
        g.fill(Path(roundedRect: CGRect(x: (CGFloat(at) + 0.5) / CGFloat(n) * z.width - 1, y: z.height / 2 - 4.5, width: 2, height: 9), cornerRadius: 1), with: .color(Tokens.ink.color))
      }
    }.accessibilityHidden(true)
  }
}

private struct MapDock: View {
  let stage: Stage
  var body: some View { HStack(spacing: 0) { MapTools(stage: stage) }.frame(maxWidth: 352).frame(height: 48).solid() }
}
private struct MapTools: View {
  let stage: Stage
  var body: some View {
    Group {
      NotesButton(stage: stage)
      Button { stage.scene?.map.fitWhole() } label: { Label("Fit map", systemImage: "arrow.down.right.and.arrow.up.left") }.symbolHint("Fit map", "arrow.down.right.and.arrow.up.left")
      Button { stage.sheet = .screens } label: { Label("Find a screen", systemImage: "list.bullet") }.disabled(stage.review.reviewable.isEmpty).symbolHint("Find a screen", "list.bullet")
      Button { stage.addVersionNote() } label: { Label("Add version note", systemImage: "plus.bubble") }.symbolHint("Add version note", "plus.bubble")
    }.buttonStyle(.symbol).frame(maxWidth: .infinity)
  }
}

// MARK: marking

private struct MarkHeader: View {
  let stage: Stage
  var body: some View {
    HStack(spacing: 0) {
      Text(stage.review.message?.text ?? title).face(Tokens.title).foregroundStyle(Tokens.ink.color).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
      if let t = stage.shown?.kind == .video ? Store.timecode(stage.playback.time) : nil { Text(t).font(Tokens.counter.font).foregroundStyle(Tokens.subtle.color).padding(.leading, 8) }
      Spacer(minLength: 8)
      MarkActions(stage: stage)
    }.padding(.leading, 16).padding(.trailing, 12)
  }
  private var title: String {
    switch stage.hand {
    case .draw(let n?): "Add mark to \(Review.number(stage.desk.real(n)))"
    case .move: "Move marks"
    default: "Mark \(stage.review.screen?.title ?? "")"
    }
  }
}
private struct MarkActions: View {
  let stage: Stage
  var body: some View {
    if case .move(let id) = stage.hand {
      Button { remove(id) } label: { Label("Delete mark", systemImage: "trash") }.buttonStyle(.symbol(44)).disabled(stage.movingMark == nil)
    }
    Button { stage.review.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.buttonStyle(.symbol(44)).disabled(!stage.review.canUndo)
    Button { stage.review.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }.buttonStyle(.symbol(44)).disabled(!stage.review.canRedo)
    Button("Done") { stage.stopMarking() }.buttonStyle(.quiet)
  }
  private func remove(_ id: String) {
    guard let i = stage.movingMark, var m = stage.review.note(id)?.marks, m.indices.contains(i) else { return }
    m.remove(at: i)
    stage.movingMark = nil
    stage.review.set(marks: m, on: id, name: "Delete Mark")
    if m.isEmpty { stage.stopMarking() }
  }
}

private struct Palette: View {
  let stage: Stage
  var vertical: Bool
  var body: some View {
    if case .move = stage.hand { if !vertical { Text("Drag a mark to move it").font(Tokens.label.font).foregroundStyle(Tokens.subtle.color) } } else if vertical { tools } else {
      HStack(spacing: 0) { tools }.frame(maxWidth: 384).frame(height: 48).solid()
    }
  }
  @ViewBuilder private var tools: some View {
    ForEach(Tool.allCases, id: \.self) { t in
      Button {
        if stage.tool != t { UISelectionFeedbackGenerator().selectionChanged() }
        (stage.tool, stage.marksHidden) = (t, false)
      } label: { Label(t.title, systemImage: t.symbol) }
        .buttonStyle(.symbol(44, chosen: stage.tool == t)).frame(maxWidth: .infinity).accessibilityAddTraits(stage.tool == t ? .isSelected : []).symbolHint(t.title, t.symbol)
    }
    let hidden = stage.marksHidden, word = hidden ? "Show marks" : "Hide marks", symbol = hidden ? "eye.slash" : "eye"
    Button { stage.marksHidden.toggle() } label: { Label(word, systemImage: symbol) }.buttonStyle(.symbol(44)).frame(maxWidth: .infinity).symbolHint(word, symbol)
    if case .draw(nil) = stage.hand {
      Button { stage.addScreenNote() } label: { Label("Add screen note", systemImage: "plus.bubble") }.buttonStyle(.symbol(44)).frame(maxWidth: .infinity).symbolHint("Add screen note", "plus.bubble")
    }
  }
}

// MARK: rails for a phone on its side

/// Scrolls only where it must, as VoiceOver reads a scroll view after everything around it.
private struct Rail<C: View>: View {
  @ViewBuilder var content: () -> C
  var body: some View {
    ViewThatFits(in: .vertical) {
      content()
      ScrollView(showsIndicators: false) { content() }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct LeadingRail: View {
  let stage: Stage
  var body: some View {
    Rail {
      VStack(spacing: 0) {
        if stage.fixing {
          Button { stage.endFixes() } label: { Label("Close review", systemImage: "xmark") }
          Button { stage.review.step(run: -1); stage.showFix() } label: { Label("Previous fix", systemImage: "chevron.left") }.disabled(!stage.review.canStep(run: -1))
          Button { stage.review.step(run: 1); stage.showFix() } label: { Label("Next fix", systemImage: "chevron.right") }.disabled(!stage.review.canStep(run: 1))
          Button { stage.review.fix.map { stage.sheet = .note($0.id) } } label: { Label("Show thread", systemImage: "text.bubble") }
          FixMenu(stage: stage) { Label("More", systemImage: "ellipsis") }
        } else if stage.hand != .look {
          MarkActions(stage: stage)
        } else if stage.comparing {
          Button { stage.comparing = false } label: { Label("Done", systemImage: "xmark") }
          if stage.canPair {
            let word = stage.paired ? "One at a time" : "Side by side", symbol = stage.paired ? "rectangle" : "rectangle.split.2x1"
            Button { stage.togglePair() } label: { Label(word, systemImage: symbol) }.symbolHint(word, symbol)
          }
        } else {
          Button { stage.sheet = .projects } label: { Label("Projects", systemImage: "folder") }.symbolHint("Projects", "folder")
          MapButton(stage: stage)
          MoreMenu(stage: stage) { Label("More", systemImage: stage.desk.isAway ? "icloud.slash" : "ellipsis") }
        }
      }.buttonStyle(.symbol).modifier(OverMap(on: stage.review.onMap && !stage.fixing)).frame(maxWidth: .infinity)
    }
  }
}

/// The map goes on under the rails, so there they need a ground of their own.
private struct OverMap: ViewModifier {
  var on: Bool, width: CGFloat = 48
  func body(content: Content) -> some View { if on { content.frame(width: width).solid() } else { content } }
}

struct TrailingRail: View {
  let stage: Stage
  var body: some View {
    Rail {
      VStack(spacing: 4) {
        if stage.fixing || stage.comparing {
          if stage.pair != nil {
            Button { (stage.side, stage.paired) = (.before, false) } label: { Text("Before").font(Tokens.caption.font) }.buttonStyle(SideButton(on: stage.shownSide == .before && !stage.paired))
            Button { (stage.side, stage.paired) = (.after, false) } label: { Text("After").font(Tokens.caption.font) }.buttonStyle(SideButton(on: stage.shownSide == .after && !stage.paired))
          }
          if stage.fixing, stage.review.run?.finished == false, let n = stage.review.fix {
            Button { stage.sheet = .reopen(n.id) } label: { Label("Reopen", systemImage: "arrow.uturn.backward") }.disabled(!stage.canDecide)
            // The symbol alone would make VoiceOver say that this is selected.
            Button { stage.accept() } label: { Image(systemName: "checkmark").accessibilityHidden(true) }.accessibilityLabel("Accept fix").disabled(!stage.canDecide).symbolHint("Accept fix", "checkmark")
          }
        } else if stage.hand != .look { Palette(stage: stage, vertical: true) } else if stage.review.onMap { MapTools(stage: stage) } else {
          NotesButton(stage: stage)
          MarkButton(stage: stage)
          Button { stage.sheet = .screens } label: { Counter(stage: stage, vertical: true) }.buttonStyle(.plain)
          VerdictMenu(stage: stage)
        }
      }.buttonStyle(.symbol).modifier(OverMap(on: stage.review.onMap && !stage.fixing)).frame(maxWidth: .infinity)
    }
  }
}
private struct SideButton: ButtonStyle {
  var on: Bool
  func makeBody(configuration c: Configuration) -> some View {
    c.label.foregroundStyle(Tokens.ink.color).frame(width: 52, height: 44).background(on ? Tokens.raised.color : .clear, in: .rect(cornerRadius: 12)).contentShape(.rect).accessibilityAddTraits(on ? .isSelected : [])
  }
}
