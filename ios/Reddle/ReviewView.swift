import ReddleCore
import ReddleLink
import SwiftUI

/// Where everything goes, for one size of the window.
struct Plan {
  var size: CGSize, safe: EdgeInsets
  /// Very large text makes the header taller.
  var big = false
  var wide: Bool { size.width > size.height }
  var room: CGRect { CGRect(x: safe.leading, y: safe.top, width: size.width - safe.leading - safe.trailing, height: size.height - safe.top - safe.bottom) }
  private var tight: Bool { !wide && room.height < 700 }
  @MainActor var header: CGFloat { big ? 64 : tight ? Tokens.Layout.compactBar : Tokens.Layout.bar }
  @MainActor var dock: CGFloat { tight ? Tokens.Layout.compactDock : Tokens.Layout.dock }
  @MainActor var air: CGFloat { tight ? 4 : 8 }

  /// The part of the window that belongs to the capture. `below` is what sits between it and the dock, `above` what sits on top of it.
  @MainActor func viewport(above: CGFloat = 0, below: CGFloat, cover: CGFloat?, rails: Bool = true) -> CGRect {
    var r: CGRect
    if wide {
      r = rails ? CGRect(x: room.minX + 52 + 4, y: room.minY + 4, width: room.width - 52 - 56 - 8, height: room.height - 8 - below) : room.insetBy(dx: 12, dy: 4)
    } else {
      r = CGRect(x: 12, y: room.minY + (rails ? header + air : 12), width: size.width - 24, height: room.height - (rails ? header + dock + 2 * air : 24) - below)
    }
    r.origin.y += above
    r.size.height -= above
    if let cover { r.size.height = max(40, cover - 12 - r.minY) }
    return r
  }
}

/// The workspace: one capture or the map, and what can be done with it.
struct ReviewView: View {
  @Bindable var stage: Stage
  @State private var panelTop: CGFloat?
  @Environment(\.accessibilityVoiceOverEnabled) private var spoken
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    ZStack(alignment: .bottom) {
      GeometryReader { g in
        let plan = Plan(size: CGSize(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing, height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom), safe: g.safeAreaInsets, big: type >= .accessibility1)
        ZStack(alignment: .topLeading) {
          SceneHost(stage: stage, viewport: viewport(plan), safe: plan.room).ignoresSafeArea().accessibilitySortPriority(2)
          MediaState(stage: stage).frame(width: viewport(plan).width, height: viewport(plan).height).offset(x: viewport(plan).minX - plan.safe.leading, y: viewport(plan).minY - plan.safe.top)
          if !writing { chrome(plan).transition(.opacity.animation(Tokens.fast.animation)) }
        }
        .animation(Tokens.fast.animation, value: writing)
      }
      .ignoresSafeArea(.keyboard)
      if writing {
        Composer(stage: stage)
          .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { panelTop = $0 }
          .transition(.move(edge: .bottom))
          .onDisappear { panelTop = nil }
      }
    }
    .animation(.snappy(duration: 0.22), value: writing)
    .sheets(stage)
    .confirmationDialog("Delete note \(stage.deleting.map(Review.number) ?? "")?", isPresented: Binding { stage.deleting != nil } set: { if !$0 { stage.deleting = nil } }, titleVisibility: .visible, presenting: stage.deleting) { id in
      Button("Delete note", role: .destructive) { stage.sheet = nil; stage.review.delete(note: id) }
      Button("Cancel", role: .cancel) { if stage.review.writing != nil { stage.review.revertText(); stage.review.finishWriting() } }
    } message: { _ in Text("You can undo this.") }
    .onChange(of: stage.review.message) { _, m in if let m { UIAccessibility.post(notification: .announcement, argument: m.text) } }
    .task(id: stage.review.message?.id) {
      guard let m = stage.review.message else { return }
      try? await Task.sleep(for: .seconds(m.action == nil ? 1.8 : spoken ? 20 : 5))
      if !Task.isCancelled { stage.review.hush(m.id) }
    }
    .onChange(of: stage.playback.time) { _, t in stage.review.time = stage.isVideo && !stage.fixing ? t : nil }
    .onChange(of: stage.desk.reach) { _, r in if r == .live { stage.images.tryAgain() } }
    .onChange(of: stage.review.ws?.version.id) { _, _ in stage.syncReleasedSuppression() }
  }

  private var writing: Bool { stage.review.writing != nil && stage.hand == .look }

  private func viewport(_ plan: Plan) -> CGRect {
    if writing { return plan.viewport(below: 0, cover: panelTop ?? plan.size.height * 0.45, rails: false) }
    if stage.halfSheet, case .note = stage.sheet, !plan.wide { return plan.viewport(below: 0, cover: plan.size.height * 0.5, rails: true) }
    return plan.viewport(above: plan.wide && NothingNew.shows(stage) ? NothingNew.height : 0, below: below(plan), cover: nil)
  }
  private func below(_ plan: Plan) -> CGFloat {
    guard stage.hand == .look, !stage.review.onMap || stage.fixing else { return 0 }
    let clip = stage.isVideo ? (plan.wide ? 56 : Tokens.Layout.transport + 8) + (stage.playback.range != nil && !plan.wide ? 44 : 0) : 0
    return clip + (plan.wide ? 0 : stage.fixing ? FixSummary.height(type) + 44 + 12 : stage.comparing ? 44 + 6 : 0)
  }

  @ViewBuilder private func chrome(_ plan: Plan) -> some View {
    if plan.wide {
      HStack(spacing: 0) {
        LeadingRail(stage: stage).frame(width: 52).accessibilityElement(children: .contain).accessibilitySortPriority(3)
        VStack(spacing: 0) {
          if NothingNew.shows(stage) { NothingNew(stage: stage).accessibilitySortPriority(4) }
          Spacer(minLength: 0)
          if showsVideo { Transport(stage: stage, slim: true).padding(.horizontal, 8).padding(.bottom, 4).accessibilityElement(children: .contain).accessibilitySortPriority(1) }
        }.frame(maxWidth: .infinity)
        TrailingRail(stage: stage).frame(width: 56).overlay(alignment: .bottom) { SideMessage(stage: stage) }
      }
    } else {
      VStack(spacing: 0) {
        Header(stage: stage).frame(height: plan.header).accessibilitySortPriority(3)
        Spacer(minLength: 0)
        VStack(spacing: 8) {
          if showsVideo { Transport(stage: stage, slim: false).padding(.horizontal, 12) }
          if stage.fixing { FixSummary(stage: stage).padding(.horizontal, 12) }
          if stage.fixing || stage.comparing { Flip(stage: stage).frame(height: 44).padding(.top, -2) }
          Dock(stage: stage).frame(height: plan.dock).padding(.horizontal, 12)
        }
      }
    }
  }
  private var showsVideo: Bool { stage.isVideo && stage.hand == .look && (!stage.review.onMap || stage.fixing) && stage.review.run?.finished != true }
}

/// What shows in place of a capture that is not there.
private struct MediaState: View {
  let stage: Stage
  @State private var slow = false
  var body: some View {
    Group {
      if stage.review.run?.finished == true { FixesDone(stage: stage) } else if stage.review.onMap {
        if stage.review.ws?.screens.isEmpty == true { none }
      } else if let c = stage.shown {
        if stage.videoFailed, c.kind == .video, stage.mediaState == .ready { Empty(title: "Can\u{2019}t play this video", text: nil, action: "Try again") { stage.tryVideoAgain() } } else {
          switch stage.mediaState {
          case .ready: Color.clear
          case .loading: if slow { ProgressView().controlSize(.large) } else { Color.clear.task(id: c.id) { slow = false; try? await Task.sleep(for: .milliseconds(300)); slow = true } }
          case .missing:
            if stage.desk.reach == .live, stage.images.isMissingOrWithheld(c) {
              Empty(title: "This capture isn\u{2019}t on this iPhone", text: "Download it again to keep reviewing.", action: "Download capture") { stage.downloadCapture(c) }
            } else {
              Empty(title: "This capture isn\u{2019}t on this iPhone", text: "Connect to your Mac to download it.", action: "Try again") { stage.desk.restart(); stage.images.tryAgain() }
            }
          case .failed: Empty(title: "Couldn\u{2019}t load this capture", text: nil, action: "Try again") { stage.images.tryAgain() }
          }
        }
      } else if stage.fixing { Color.clear } else { none }
    }
    .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
    .allowsHitTesting(stage.mediaState == .missing || stage.mediaState == .failed || stage.videoFailed || stage.shown == nil && !stage.review.onMap || stage.review.run?.finished == true)
    .onChange(of: stage.shown?.id) { slow = false }
  }
  private var none: some View {
    Empty(title: "No screens yet", text: "Ask your agent to add captures to \(stage.review.ws.map { "\($0.project.name) \($0.version.name)" } ?? "this version").", action: "Switch project") { stage.sheet = .projects }
  }
}

struct FaceFont: ViewModifier {
  var face: Tokens.Face
  @Environment(\.dynamicTypeSize) private var size
  func body(content: Content) -> some View { content.font(Font(face.scaled(for: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))))) }
}
extension View {
  /// A face from the design that grows with the reader's text size.
  func face(_ f: Tokens.Face) -> some View { modifier(FaceFont(face: f)) }
}
