import Network
import ReddleCore
import ReddleLink
import SwiftUI

@main struct ReddleApp: App {
  @State private var stage = Stage(home: ReddleApp.home)
  @State private var paths = Paths()
  @Environment(\.scenePhase) private var phase

  /// Everything the phone keeps. Not in the caches folder, as notes that are not sent yet must not disappear.
  static let home: URL = {
    let u = URL.applicationSupportDirectory.appendingPathComponent("Reddle")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  var body: some Scene {
    WindowGroup {
      RootView(stage: stage)
        .tint(Tokens.accent.color)
        .onOpenURL { u in if let to = Link.address(u.absoluteString) { stage.wanted = to.absoluteString } }
    }
    .commands { Keys(stage: stage) }
    .onChange(of: phase, initial: true) { _, now in
      switch now {
      case .active:
        stage.desk.start()
        paths.watch { stage.desk.reachable() }
      case .background: leave()
      default: stage.review.save()
      }
    }
  }

  /// Uses the few seconds iOS gives to send what is still here.
  private func leave() {
    stage.playback.pause()
    stage.review.save()
    let app = UIApplication.shared
    var id = UIBackgroundTaskIdentifier.invalid
    func done() { if id != .invalid { app.endBackgroundTask(id); id = .invalid } }
    id = app.beginBackgroundTask { done() }
    Task {
      await stage.desk.finish()
      if UIApplication.shared.applicationState == .background { stage.desk.stop() }
      done()
    }
  }
}

/// For a keyboard that is connected to the phone.
struct Keys: Commands {
  let stage: Stage
  var body: some Commands {
    let busy = stage.sheet != nil || stage.connecting || stage.review.ws == nil, writing = stage.review.writing != nil
    CommandGroup(replacing: .undoRedo) {
      Button("Undo") { stage.undo() }.keyboardShortcut("z").disabled(busy || !stage.review.canUndo)
      Button("Redo") { stage.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(busy || !stage.review.canRedo)
    }
    CommandMenu("Review") {
      Button("Previous screen") { stage.step(-1) }.keyboardShortcut(.leftArrow, modifiers: []).disabled(busy || writing || stage.hand != .look || stage.fixing)
      Button("Next screen") { stage.step(1) }.keyboardShortcut(.rightArrow, modifiers: []).disabled(busy || writing || stage.hand != .look || stage.fixing)
      Button("Finish note") { stage.finishWriting() }.keyboardShortcut(.return).disabled(busy || !writing)
      Button("Close") { if writing { stage.finishWriting() } else if stage.hand != .look { stage.stopMarking() } else { stage.endFixes() } }
        .keyboardShortcut(.escape, modifiers: []).disabled(busy || !writing && stage.hand == .look && !stage.fixing)
    }
  }
}

/// Notices when the phone gets another network, or Tailscale comes up.
@MainActor final class Paths {
  private var monitor: NWPathMonitor?
  func watch(_ changed: @escaping @MainActor () -> Void) {
    guard monitor == nil else { return }
    let m = NWPathMonitor()
    m.pathUpdateHandler = { p in if p.status == .satisfied { Task { @MainActor in changed() } } }
    m.start(queue: .main)
    monitor = m
  }
}

struct RootView: View {
  let stage: Stage
  var body: some View {
    ZStack {
      Tokens.desk.color.ignoresSafeArea()
      if stage.desk.mac == nil || stage.connecting { ConnectView(stage: stage) } else if stage.review.ws != nil { ReviewView(stage: stage) } else { Waiting(stage: stage) }
    }
    .onChange(of: stage.wanted) { _, w in if w != nil { stage.sheet = nil; stage.connecting = true } }
  }
}

/// Nothing to show yet, and why.
private struct Waiting: View {
  let stage: Stage
  var body: some View {
    Group {
      if stage.desk.library == nil, case .away(let a) = stage.desk.reach {
        Empty(title: "Can\u{2019}t load your projects", text: a.text, action: "Try again") { stage.desk.restart() }
      } else if stage.desk.library == nil {
        HStack(spacing: 12) { ProgressView(); Text("Loading projects\u{2026}").face(Tokens.body) }
      } else if stage.desk.library?.contains(where: { !$0.versions.isEmpty }) != true {
        Empty(title: "No projects yet", text: "Ask your agent to add a project on your Mac.")
      } else {
        HStack(spacing: 12) { ProgressView(); Text("Loading screens\u{2026}").face(Tokens.body) }
      }
    }
    .foregroundStyle(Tokens.ink.color)
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(alignment: .bottom) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 20) {
          Button("Manage downloads") { stage.sheet = .downloads }.buttonStyle(.quiet)
          Button("Connection") { stage.sheet = .connection }.buttonStyle(.quiet)
        }
        VStack(spacing: 4) {
          Button("Manage downloads") { stage.sheet = .downloads }.buttonStyle(.quiet)
          Button("Connection") { stage.sheet = .connection }.buttonStyle(.quiet)
        }
      }.padding(.horizontal, 20).padding(.bottom, 12)
    }
    .sheets(stage)
  }
}

struct Empty: View {
  var title: String, text: String? = nil, action: String? = nil
  var run: () -> Void = {}
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).face(Tokens.heading).accessibilityAddTraits(.isHeader)
      if let text { Text(text).face(Tokens.body).foregroundStyle(Tokens.subtle.color) }
      if let action { Button(action, action: run).buttonStyle(.main).fixedSize(horizontal: false, vertical: true).padding(.top, 8) }
    }
    .foregroundStyle(Tokens.ink.color)
    .frame(maxWidth: 340, alignment: .leading)
  }
}

// MARK: buttons

/// Ink-filled, for the one thing to do next.
struct MainButton: ButtonStyle {
  @Environment(\.isEnabled) private var on
  func makeBody(configuration c: Configuration) -> some View {
    c.label.face(Tokens.control).fontWeight(.semibold).multilineTextAlignment(.center)
      .foregroundStyle(on ? Tokens.surface.color : Tokens.muted.color)
      .padding(.horizontal, 20).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 48)
      .background(on ? Tokens.ink.color : Tokens.inset.color, in: .capsule)
      .opacity(c.isPressed ? 0.75 : 1)
      .contentShape(.capsule)
  }
}
/// Only words.
struct QuietButton: ButtonStyle {
  @Environment(\.isEnabled) private var on
  func makeBody(configuration c: Configuration) -> some View {
    c.label.face(Tokens.control).foregroundStyle(on ? Tokens.accent.color : Tokens.muted.color)
      .frame(minWidth: 44, minHeight: 44).opacity(c.isPressed ? 0.5 : 1).contentShape(.rect)
  }
}
/// A symbol in a dock, a rail or a header.
struct SymbolButton: ButtonStyle {
  var size: CGFloat = 48, chosen = false
  @Environment(\.isEnabled) private var on
  func makeBody(configuration c: Configuration) -> some View {
    c.label.labelStyle(.iconOnly).font(.system(size: 20)).imageScale(.medium)
      .foregroundStyle(!on ? Tokens.muted.color.opacity(0.6) : chosen ? Tokens.accent.color : Tokens.ink.color)
      .frame(width: size, height: size)
      .background { if chosen || c.isPressed { RoundedRectangle(cornerRadius: 20).fill(chosen ? Tokens.tint.color : Tokens.pressed.color).frame(width: size - 6, height: 40) } }
      .contentShape(.rect)
  }
}
extension ButtonStyle where Self == MainButton { static var main: MainButton { MainButton() } }
extension ButtonStyle where Self == QuietButton { static var quiet: QuietButton { QuietButton() } }
extension ButtonStyle where Self == SymbolButton {
  static var symbol: SymbolButton { SymbolButton() }
  static func symbol(_ size: CGFloat = 48, chosen: Bool = false) -> SymbolButton { SymbolButton(size: size, chosen: chosen) }
}

extension View {
  /// A solid control that floats over the desk.
  func solid(_ radius: CGFloat = Tokens.Radius.dock) -> some View {
    let a = Tokens.dockShadow[0], b = Tokens.dockShadow[1]
    return background {
      RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Tokens.surface.color)
        .shadow(color: a.tint.color, radius: a.radius, y: a.y).shadow(color: b.tint.color, radius: b.radius, y: b.y)
        .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Tokens.line.color, lineWidth: 1 / 3) }
    }
  }
  func symbolHint(_ title: String, _ symbol: String) -> some View { accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) } }
}
