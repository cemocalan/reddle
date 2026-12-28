import ReddleCore
import ReddleLink
import SwiftUI

extension Stage {
  /// The evidence is on show and nothing covers it.
  var canDecide: Bool { review.canDecide && sheet == nil && settled && (shown == nil || mediaState == .ready) }
  func accept() {
    guard canDecide, let n = review.fix else { return }
    review.accept(n.id)
    decided()
  }
  func decided() {
    // A second tap must not decide the next one too.
    settled = false
    Task { try? await Task.sleep(for: .milliseconds(350)); settled = true }
    playback.pause()
    showFix()
    if review.run?.finished == true { UINotificationFeedbackGenerator().notificationOccurred(.success) }
  }
}

/// Before or after. A tap switches, holding shows the other one only as long as the finger is down.
struct Flip: View {
  let stage: Stage
  @State private var press: (side: Side, at: Date)?
  private let half: CGFloat = 88
  var body: some View {
    if stage.pair == nil {
      if stage.review.run?.finished != true, stage.review.fix != nil { Text("No new capture").face(Tokens.label).foregroundStyle(Tokens.subtle.color) }
    } else {
      HStack(spacing: 0) {
        ForEach([Side.before, .after], id: \.self) { s in
          Text(s == .before ? "Before" : "After").face(Tokens.control).dynamicTypeSize(...DynamicTypeSize.accessibility1).foregroundStyle(Tokens.ink.color).frame(width: half, height: 38)
            .background { if stage.shownSide == s { Capsule().fill(Tokens.raised.color).shadow(color: .black.opacity(0.1), radius: 3, y: 1) } }
            .accessibilityElement().accessibilityLabel(s == .before ? "Before" : "After").accessibilityAddTraits(stage.side == s ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { stage.side = s; UIAccessibility.post(notification: .announcement, argument: s == .before ? "Before" : "After") }
        }
      }
      .padding(3).background(Tokens.inset.color, in: .capsule).overlay { Capsule().strokeBorder(Tokens.line.color, lineWidth: 1 / 3) }.contentShape(.capsule)
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { g in
            if press == nil {
              let s: Side = g.startLocation.x < half + 3 ? .before : .after
              press = (s, .now)
              stage.peek = s
            } else if hypot(g.translation.width, g.translation.height) > 12 { stage.peek = nil }
          }
          .onEnded { g in
            if let p = press, stage.peek != nil, Date.now.timeIntervalSince(p.at) < 0.18, hypot(g.translation.width, g.translation.height) <= 12 { stage.side = p.side }
            (press, stage.peek) = (nil, nil)
          })
    }
  }
}

/// What the note says and what the agent answered, in two lines, or a few more when the text is very large.
struct FixSummary: View {
  let stage: Stage
  @Environment(\.dynamicTypeSize) private var size
  private static let most = DynamicTypeSize.accessibility2
  static func height(_ size: DynamicTypeSize) -> CGFloat {
    guard size >= .accessibility1 else { return 52 }
    let t = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(min(size, most)))
    return ceil(20 + 2 * Tokens.label.scaled(for: t).lineHeight + Tokens.caption.scaled(for: t).lineHeight)
  }
  var body: some View {
    let big = size >= .accessibility1
    if let n = stage.review.fix, stage.review.run?.finished == false {
      Button { stage.halfSheet = false; stage.sheet = .note(n.id) } label: {
        HStack(spacing: 10) {
          Text(Review.number(n.id)).face(Tokens.title).foregroundStyle(Tokens.accent.color)
          VStack(alignment: .leading, spacing: 0) {
            Text(n.body.isEmpty ? "Marked area" : n.body).face(Tokens.label).foregroundStyle(Tokens.ink.color).lineLimit(big ? 2 : 1)
            if let r = n.replies.last { Text(r.body).face(Tokens.caption).foregroundStyle(Tokens.subtle.color).lineLimit(1) }
          }.frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.up").font(.system(size: 14, weight: .semibold)).foregroundStyle(Tokens.ink.color)
        }.padding(.horizontal, 14).frame(height: FixSummary.height(size)).solid(16).contentShape(.rect)
      }.buttonStyle(.plain).accessibilityHint("Show thread").dynamicTypeSize(...FixSummary.most)
    }
  }
}

struct FixDock: View {
  let stage: Stage
  @Environment(\.dynamicTypeSize) private var size
  var body: some View {
    if let r = stage.review.run, !r.finished, let n = stage.review.fix {
      // Very large words need the whole width. The way to the other fixes is in the header then.
      let big = size >= .accessibility1
      HStack(spacing: 0) {
        if !big { FixStep(stage: stage, by: -1) }
        if n.status == .resolved {
          if big { Button("Reopen") { stage.sheet = .reopen(n.id) }.buttonStyle(SecondButton()).disabled(!stage.canDecide) } else {
            Button("Reopen") { stage.sheet = .reopen(n.id) }.face(Tokens.control).foregroundStyle(stage.canDecide ? Tokens.ink.color : Tokens.muted.color).frame(width: 96, height: 48).contentShape(.rect).buttonStyle(.plain).disabled(!stage.canDecide)
          }
          Button { stage.accept() } label: { ViewThatFits(in: .horizontal) { Label("Accept fix", systemImage: "checkmark"); Text("Accept fix") } }.buttonStyle(.main).accessibilityLabel("Accept fix").padding(.leading, 8).disabled(!stage.canDecide)
        } else {
          Label(n.status == .closed ? "Accepted" : "Reopened", systemImage: n.status.symbol).face(Tokens.control).foregroundStyle(n.status.colour).frame(maxWidth: .infinity, minHeight: 48)
        }
        if !big { FixStep(stage: stage, by: 1) }
      }.minimumScaleFactor(0.6).dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
  }
}
struct FixStep: View {
  let stage: Stage, by: Int
  var body: some View {
    Button { stage.review.step(run: by); stage.showFix() } label: { Label(by < 0 ? "Previous fix" : "Next fix", systemImage: by < 0 ? "chevron.left" : "chevron.right") }.buttonStyle(.symbol(44)).disabled(!stage.review.canStep(run: by))
  }
}

/// Says that there is nothing to compare, where a phone on its side has no other words. Without it an old capture looks like a fix.
struct NothingNew: View {
  let stage: Stage
  static let height: CGFloat = 32
  @MainActor static func shows(_ stage: Stage) -> Bool { stage.fixing && stage.pair == nil && stage.shown != nil && stage.review.run?.finished == false }
  var body: some View {
    if let n = stage.review.fix {
      Button { stage.sheet = .note(n.id) } label: {
        HStack(spacing: 8) {
          Text(Review.number(n.id)).foregroundStyle(Tokens.accent.color)
          Text("No new capture").foregroundStyle(Tokens.ink.color)
          Image(systemName: "text.bubble").font(.system(size: 14)).foregroundStyle(Tokens.subtle.color)
        }.font(Tokens.label.font).padding(.horizontal, 14).frame(height: NothingNew.height).contentShape(.rect.inset(by: -6))
      }.buttonStyle(.plain).accessibilityLabel("No new capture for note \(Review.number(n.id))").accessibilityHint("Show thread")
    }
  }
}

struct FixMenu<L: View>: View {
  let stage: Stage
  @ViewBuilder var label: () -> L
  var body: some View {
    Menu {
      Button("Fit", systemImage: "arrow.down.right.and.arrow.up.left") { stage.scene?.canvas.fitWhole() }
      Button("Fit width", systemImage: "arrow.left.and.right") { stage.scene?.canvas.fitWidth() }
      if stage.canPair { Button(stage.paired ? "One at a time" : "Side by side", systemImage: "rectangle.split.2x1") { stage.togglePair() } }
      Divider()
      Button("Undo", systemImage: "arrow.uturn.backward") { stage.undo() }.disabled(!stage.review.canUndo)
      Button("Redo", systemImage: "arrow.uturn.forward") { stage.redo() }.disabled(!stage.review.canRedo)
      Button("Connection", systemImage: stage.desk.isAway ? "icloud.slash" : "network") { stage.sheet = .connection }
    } label: { label() }.menuLook()
  }
}

struct FixesDone: View {
  let stage: Stage
  var body: some View {
    let more = stage.review.ws?.notes(for: .resolved).count ?? 0
    VStack(alignment: .leading, spacing: 12) {
      Text(more == 0 ? "No resolved notes" : "\(Say.count(more, "more fix")) to review").face(Tokens.heading).foregroundStyle(Tokens.ink.color).accessibilityAddTraits(.isHeader)
      if more > 0 { Button("Review fixes") { stage.review.startRun(); stage.showFix() }.buttonStyle(.main) }
      Button("Return to review") { stage.endFixes(returning: false) }.buttonStyle(SecondButton())
    }.frame(maxWidth: 340)
  }
}

/// Sending a fix back, with or without a word about why.
struct ReopenSheet: View {
  let stage: Stage, id: String
  @State private var text = ""
  var body: some View {
    NavigationStack {
      TextBox(text: $text, hint: "Add a reply\u{2026}", most: 220, focused: true, name: "Reply").padding(16).frame(maxHeight: .infinity, alignment: .top)
        .background(Tokens.raised.color)
        .navigationTitle("Reopen note \(Review.number(stage.desk.real(id)))").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { stage.sheet = nil } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Reopen") {
              stage.sheet = nil
              stage.review.replies[id] = nil
              stage.review.reopen(id, reply: text)
              if stage.fixing { stage.decided() }
            }
          }
        }
    }
    .onAppear { text = stage.review.replies[id] ?? "" }
    .onChange(of: text) { stage.review.replies[id] = text.isEmpty ? nil : text }
    .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
  }
}
