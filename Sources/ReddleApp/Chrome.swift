import ReddleCore
import SwiftUI

// MARK: - Shared pieces

struct Quiet: ButtonStyle {
  var active = false
  var square = false
  @State private var hover = false
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.horizontal, square ? 0 : 10)
      .frame(minWidth: square ? 32 : nil, minHeight: 32)
      .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
        .fill(configuration.isPressed ? Tokens.pressed.color : active || hover && enabled ? Tokens.hover.color : .clear))
      .contentShape(Rectangle())
      .opacity(enabled ? 1 : 0.35)
      .onHover { hover = $0 }
      .animation(Tokens.fast.animation, value: hover)
  }
}

struct Primary: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(Tokens.surface.color)
      .padding(.horizontal, 14)
      .frame(minHeight: 32)
      .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).fill(Tokens.ink.color.opacity(configuration.isPressed ? 0.8 : 1)))
      .contentShape(Rectangle())
      .opacity(enabled ? 1 : 0.35)
  }
}

struct Floating: ViewModifier {
  var radius = Tokens.Radius.dock
  var fill = Tokens.surface
  var shadows = Tokens.dockShadow
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    content
      .background(
        shape.fill(fill.color)
          .shadow(color: shadows[0].tint.color, radius: shadows[0].radius, y: shadows[0].y)
          .shadow(color: shadows[1].tint.color, radius: shadows[1].radius, y: shadows[1].y))
      .overlay(shape.strokeBorder(Tokens.ink.color.opacity(0.1), lineWidth: 1))
  }
}
extension View {
  func floating(radius: CGFloat = Tokens.Radius.dock) -> some View { modifier(Floating(radius: radius)) }
  func face(_ f: Tokens.Face) -> some View { font(f.font) }
}

extension View {
  /// Pickers open over captures of any brightness, so nothing may shine through.
  func opaque() -> some View { background(Tokens.raised.color).presentationBackground(Tokens.raised.color) }
}

/// Width of a label in the control face.
@MainActor func measure(_ s: String) -> CGFloat { measure(s, Tokens.control.ns) }
@MainActor func measure(_ s: String, _ font: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) + 1 }

/// " · dark-mode" after a version name: the branch its screens came from.
struct PlaceSuffix: View {
  var label: String
  var width: CGFloat
  static var gap: CGFloat { 12 + measure("·", Tokens.label.ns) }
  var body: some View {
    HStack(spacing: 6) {
      Text("·")
      Text(label).frame(width: width, alignment: .leading)
    }.padding(.leading, 6).face(Tokens.label).foregroundStyle(Tokens.subtle.color)
  }
}

/// Version, branch and folder on lines of their own, for tooltips.
func placeLines(_ project: String, _ v: Version) -> String {
  let p = v.place
  return ["\(project) \(v.name)", p.map { !$0.branch.isEmpty ? "Branch \($0.branch)" : !$0.commit.isEmpty ? "Commit \($0.commit)" : "" } ?? "", p?.folder ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
}

struct SymbolLabel: View {
  var title: String
  var symbol: String
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).font(.system(size: 14)).accessibilityHidden(true)  // a checkmark would say "selected"
      Text(title)
    }
  }
}

// MARK: - Root

struct RootView: View {
  @Bindable var model: AppModel
  var body: some View {
    VStack(spacing: 0) {
      TitleBar(model: model)
      HStack(spacing: 0) {
        Workbench(model: model)
        if model.notesOpen, model.ws != nil {
          NotesPanel(model: model).frame(width: Tokens.Layout.panel)
        }
      }
    }
    .background(Tokens.desk.color)
    .foregroundStyle(Tokens.ink.color)
    .face(Tokens.control)
    .tint(Tokens.accent.color)
    .ignoresSafeArea()
    .sheet(isPresented: $model.handoffOpen) { HandoffSheet(model: model) }
    .sheet(isPresented: $model.phoneOpen) { PhoneSheet(model: model) }
    .sheet(isPresented: $model.helpOpen) { HelpSheet() }
    .sheet(item: $model.clearing) { ClearSheet(model: model, screen: $0.screen) }
    .sheet(item: $model.asking) { QuestionSheet(model: model, q: $0) }
    .sheet(isPresented: $model.managing) { ManageSheet(model: model) }
  }
}

struct CanvasHost: NSViewRepresentable {
  let model: AppModel
  func makeNSView(context: Context) -> CanvasView {
    let v = CanvasView(model: model)
    v.reload(fresh: true)
    return v
  }
  func updateNSView(_ v: CanvasView, context: Context) {}
}

struct Workbench: View {
  @Bindable var model: AppModel
  var body: some View {
    GeometryReader { geo in
      ZStack {
        CanvasHost(model: model)
        if let why = model.failure {
          EmptyMessage(title: "Couldn't open Reddle data", detail: why, action: "Try again") { model.open() }
        } else if model.ws == nil {
          let detail = "Ask your agent to add a project and its captures with reddle."
          if model.removed.isEmpty { EmptyMessage(title: "No projects yet", detail: detail, action: "Copy instructions", run: copyInstructions) } else {
            EmptyMessage(title: "No active projects", detail: detail, action: "Manage projects\u{2026}", other: ("Copy instructions", copyInstructions)) { model.startManaging(.deleted) }
          }
        } else if model.ws?.screens.isEmpty ?? true {
          EmptyMessage(title: "No screens yet", detail: "Ask your agent to add captures to \(model.ws?.version.name ?? "this version").", action: "Switch project") { model.switcherOpen = true }
        } else {
          controls(geo.size)
        }
        if model.ws == nil || model.ws?.screens.isEmpty ?? true { StatusLine(model: model, width: geo.size.width).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 24) }
      }
    }
    .clipped()
  }

  private func copyInstructions() {
    NSPasteboard.app.clearContents()
    NSPasteboard.app.setString(
      "Use the reddle command to add this project and a version, group its captures into flows and connect the screens in review order. Run reddle help and reddle help manifest first.",
      forType: .string)
    model.status = Status(text: "Instructions copied")
  }

  @ViewBuilder private func controls(_ size: CGSize) -> some View {
    let side: CGFloat = size.width < 760 ? 6 : 16
    ToolPalette(model: model).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).padding(.leading, size.width < 760 ? 10 : 20)
    if model.mode == .screen {
      TitleButton(model: model, maxWidth: size.width - (size.width < 850 ? 152 : 272))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: size.width < 850 ? .topLeading : .top)
        .padding(.top, 10).padding(.horizontal, size.width < 850 ? 16 : 0)
      HStack(spacing: 4) {
        if model.olderCaptureId != nil, model.fixNote == nil {
          Text("Earlier capture").foregroundStyle(Tokens.subtle.color)
          Button("Show latest") { model.showLatest() }.buttonStyle(Quiet())
        } else if let n = model.fixNote, n.fixCaptureId == nil {
          Text("No new capture").foregroundStyle(Tokens.subtle.color)
        } else if model.screen?.previous != nil, model.fixNote == nil {
          Button { model.toggleCompare() } label: { SymbolLabel(title: "Compare", symbol: "rectangle.split.2x1") }
            .buttonStyle(Quiet(active: model.comparing)).help("Compare before and after (C)")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, 10).padding(.trailing, 16)
    } else {
      Button { model.addVersionNote() } label: {
        HStack(spacing: 8) {
          SymbolLabel(title: "Add version note", symbol: "plus.bubble")
          if model.ws?.notes.contains(where: { $0.target == .version && $0.status != .closed && !$0.isEmpty }) ?? false {
            Circle().fill(Tokens.accent.color).frame(width: 6, height: 6).accessibilityLabel("Has a note")
          }
        }
      }
        .buttonStyle(Quiet()).help("Add a note about the whole version").modifier(Legible(on: true))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, 10).padding(.trailing, 16)
    }
    ZoomCorner(model: model).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(.leading, side).padding(.bottom, 26)
    Button { model.helpOpen = true } label: { Image(systemName: "questionmark.circle").font(.system(size: 15)) }
      .buttonStyle(Quiet(square: true)).foregroundStyle(Tokens.subtle.color).help("Keyboard shortcuts").accessibilityLabel("Keyboard shortcuts")
      .modifier(Legible(on: model.mode == .map))
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.trailing, side).padding(.bottom, 26)
    VStack(spacing: 10) {
      StatusLine(model: model, width: size.width)
      if model.panes.contains(where: { $0.kind == .video }) { Transport(model: model, width: min(660, size.width - 64)) }
      if model.fixNote != nil { FixDock(model: model) } else if model.mode == .screen { Navigator(model: model) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 20)
  }
}

struct EmptyMessage: View {
  var title: String, detail: String, action: String
  var other: (title: String, run: () -> Void)?
  var run: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).face(Tokens.heading)
      Text(detail).face(Tokens.body).foregroundStyle(Tokens.subtle.color).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Button(action, action: run).buttonStyle(Primary())
        if let other { Button(other.title, action: other.run).buttonStyle(Quiet()) }
      }.padding(.top, 8)
    }
    .frame(maxWidth: 360, alignment: .leading)
  }
}

/// One line. Only the name in it gives way.
struct StatusText: View {
  var s: Status
  var body: some View {
    HStack(spacing: 0) {
      if !s.before.isEmpty { Text(s.before).lineLimit(s.name.isEmpty ? 2 : 1).fixedSize(horizontal: !s.name.isEmpty, vertical: false) }
      if !s.name.isEmpty { Text(s.name).lineLimit(1).truncationMode(.middle) }
      if !s.after.isEmpty { Text(s.after).fixedSize() }
    }.accessibilityElement(children: .ignore).accessibilityLabel(s.text).accessibilityAddTraits(.isStaticText)
  }
}

struct StatusLine: View {
  let model: AppModel, width: CGFloat
  var body: some View {
    if let s = model.status, !model.managing {
      HStack(spacing: 4) {
        StatusText(s: s).padding(.leading, 14).padding(.trailing, s.action == nil ? 14 : 4)
        if let a = s.action { Button(a) { s.run?(); model.status = nil }.buttonStyle(Quiet()).foregroundStyle(Tokens.accent.color).fixedSize() }
      }
      .frame(height: 36).floating().frame(maxWidth: min(480, width - 32)).transition(.opacity)
      .accessibilityAddTraits(.updatesFrequently)
    }
  }
}

// MARK: - Title bar

struct TitleBar: View {
  @Bindable var model: AppModel
  var body: some View {
    GeometryReader { geo in
      ZStack {
        WindowDrag()
        HStack(spacing: 8) {
          if let ws = model.ws {
            Button { model.switcherOpen.toggle() } label: {
              // A long project name never shrinks below 120 points, and a long version name never pushes it out.
              let room = min(300, geo.size.width / 2 - 106 - 86) - 20 - 16 - 14
              let version = min(measure(ws.version.name), max(132, room - measure(ws.project.name))), project = min(measure(ws.project.name), room - version)
              let place = model.placeLabel ?? "", left = min(144, room - project - version - PlaceSuffix.gap), wide = measure(place, Tokens.label.ns)
              HStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                  Text(ws.project.name).frame(width: project, alignment: .leading).padding(.trailing, 8)
                  Text(ws.version.name).foregroundStyle(Tokens.subtle.color).frame(width: version, alignment: .leading)
                  if !place.isEmpty, wide <= left || left >= 56 { PlaceSuffix(label: place, width: min(wide, left)) }
                }
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium)).foregroundStyle(Tokens.subtle.color)
              }.lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(Quiet(active: model.switcherOpen)).fixedSize()
            .help("\(placeLines(ws.project.name, ws.version))\nSwitch project (⌘O)")
            .accessibilityLabel("\(ws.project.name) \(ws.version.name)\(model.placeLabel.map { ", \($0)" } ?? ""). Switch project")
            .popover(isPresented: $model.switcherOpen, arrowEdge: .bottom) { Switcher(model: model) }
          }
          Spacer()
          if model.ws != nil {
            Button { model.setNotes(open: !model.notesOpen) } label: {
              HStack(spacing: 8) {
                Image(systemName: "text.bubble").font(.system(size: 14))
                  .overlay(alignment: .topTrailing) {
                    if model.fixCount > 0 { Circle().fill(Tokens.pending.color).frame(width: 6, height: 6).offset(x: 4, y: -2) }
                  }
                Text("Notes")
              }
            }
            .buttonStyle(Quiet(active: model.notesOpen)).help("Show or hide notes (⇧⌘N)")
            .accessibilityLabel(model.fixCount > 0 ? "Notes, \(model.fixCount) to check" : "Notes")
            Button { model.closeEditor(); model.playback.pause(); model.handoffOpen = true } label: { SymbolLabel(title: "Hand off", symbol: "square.and.arrow.up") }
              .buttonStyle(Primary()).disabled(!model.canHandOff).help("Hand off notes to an agent (⇧⌘E)")
          }
        }
        .padding(.leading, 86).padding(.trailing, 16)
        if !(model.ws?.screens.isEmpty ?? true) { ModePicker(model: model) }
      }
    }
    .frame(height: Tokens.Layout.bar)
    .background(Tokens.surface.color)
    .overlay(alignment: .bottom) { Rectangle().fill(Tokens.line.color).frame(height: 1) }
  }
}

struct ModePicker: View {
  let model: AppModel
  var body: some View {
    HStack(spacing: 2) {
      segment(.screen, "Screen", "rectangle")
      segment(.map, "Map", "arrow.triangle.branch")
    }
    .padding(2)
    .background(RoundedRectangle(cornerRadius: Tokens.Radius.control + 1, style: .continuous).fill(Tokens.inset.color))
    .accessibilityElement(children: .contain).accessibilityLabel("View")
  }
  private func segment(_ m: Mode, _ title: String, _ symbol: String) -> some View {
    let on = model.mode == m
    return Button { model.setMode(m) } label: {
      SymbolLabel(title: title, symbol: symbol).padding(.horizontal, 12).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Tokens.raised.color : .clear).shadow(color: .black.opacity(on ? 0.08 : 0), radius: 1, y: 0.5))
        .foregroundStyle(on ? Tokens.ink.color : Tokens.subtle.color).contentShape(Rectangle())
    }
    .buttonStyle(.plain).disabled(m == .screen && model.reviewable.isEmpty)
    .help(m == .screen ? "Review one screen at a time (M)" : "See how screens connect (M)")
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

/// Empty title bar space moves the window and honours the double-click setting.
struct WindowDrag: NSViewRepresentable {
  final class V: NSView {
    override func mouseDown(with e: NSEvent) {
      if e.clickCount == 2 {
        let act = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        if act == "Minimize" { window?.performMiniaturize(nil) } else if act != "None" { window?.performZoom(nil) }
      } else { window?.performDrag(with: e) }
    }
  }
  func makeNSView(context: Context) -> V { V() }
  func updateNSView(_ v: V, context: Context) {}
}

// MARK: - Pickers

struct Picker<Row: Identifiable, Content: View>: View {
  var prompt: String
  var none: String
  @Binding var query: String
  var rows: [Row]
  var current: Row.ID?
  var height: CGFloat
  var pick: (Row) -> Void
  @ViewBuilder var content: (Row, Bool) -> Content
  @State private var cursor: Row.ID?
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Tokens.subtle.color)
        TextField(prompt, text: $query).textFieldStyle(.plain).focused($focused)
          .onKeyPress(.downArrow) { move(1); return .handled }
          .onKeyPress(.upArrow) { move(-1); return .handled }
          .onSubmit { if let r = rows.first(where: { $0.id == cursor }) ?? rows.first { pick(r) } }
      }
      .padding(.horizontal, 8).frame(height: 28)
      .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).fill(Tokens.inset.color))
      if rows.isEmpty { Text(none).foregroundStyle(Tokens.subtle.color).frame(maxWidth: .infinity, minHeight: 44) }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) { ForEach(rows) { r in content(r, r.id == cursor).id(r.id) } }
        }
        .frame(height: height)
        .onAppear { cursor = current; focused = true; if let current { proxy.scrollTo(current, anchor: .center) } }
        .onChange(of: cursor) { if let cursor { proxy.scrollTo(cursor) } }
        .onChange(of: query) { cursor = query.isEmpty ? current : rows.first?.id }
      }
    }
    .padding(12).face(Tokens.control).foregroundStyle(Tokens.ink.color)
    .scrollContentBackground(.hidden).background(Tokens.raised.color)
  }
  private func move(_ d: Int) {
    let i = rows.firstIndex { $0.id == cursor }
    let j = i.map { $0 + d } ?? 0
    if rows.indices.contains(j) { cursor = rows[j].id }
  }
}

struct PickRow<Content: View>: View {
  var lit: Bool
  var run: () -> Void
  @ViewBuilder var content: Content
  @State private var hover = false
  var body: some View {
    Button(action: run) {
      content.padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Tokens.Radius.small, style: .continuous).fill(lit ? Tokens.inset.color : hover ? Tokens.hover.color : .clear))
        .contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hover = $0 }
  }
}

struct Switcher: View {
  let model: AppModel
  @State private var query = ""
  struct Item: Identifiable { var id: String; var project: Project; var v: VersionSummary; var place: String; var first: Bool }
  private var items: [Item] {
    model.library.flatMap { p in
      let all = p.versions.map(\.version)
      return p.versions.filter { v in
        let at = v.version.place
        return query.isEmpty || "\(p.project.name) \(v.version.name) \(at?.branch ?? "") \(at?.commit ?? "") \(at?.folder ?? "")".localizedCaseInsensitiveContains(query)
      }
      .enumerated().map { Item(id: $1.id, project: p.project, v: $1, place: $1.version.placeLabel(among: all, full: true) ?? "", first: $0 == 0) }
    }
  }
  var body: some View {
    VStack(spacing: 0) {
      list
      Rectangle().fill(Tokens.rule.color).frame(height: 1)
      Button { model.startManaging() } label: { SymbolLabel(title: "Manage projects\u{2026}", symbol: "folder") }.buttonStyle(Quiet()).padding(8)
    }
    .frame(width: 360).opaque()
  }
  private var list: some View {
    // Rows come in as you scroll, so the popover has to be told how high they all are.
    let rows = items, height = CGFloat(rows.count * 44 + rows.count(where: \.first) * 32)
    return Picker(prompt: "Find a project or version", none: "No matching versions", query: $query, rows: rows, current: model.ws?.version.id, height: min(400, height), pick: go) { item, lit in
      VStack(alignment: .leading, spacing: 0) {
        if item.first { Text(item.project.name).face(Tokens.label).foregroundStyle(Tokens.subtle.color).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading).frame(height: 28, alignment: .bottomLeading).padding(.bottom, 4).contentShape(Rectangle()).contextMenu { ProjectMenu(model: model, id: item.project.id) } }
        PickRow(lit: lit, run: { go(item) }) {
          HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
              title(item)
              Text(detail(item.v)).face(Tokens.caption).foregroundStyle(item.v.resolved > 0 ? Tokens.pending.color : Tokens.subtle.color)
            }
            Spacer(minLength: 0)
            Image(systemName: "checkmark").font(.system(size: 12, weight: .medium)).opacity(item.id == model.ws?.version.id ? 1 : 0).frame(width: 20, alignment: .trailing)
              .accessibilityHidden(item.id != model.ws?.version.id)
          }.frame(height: 44)
        }.help(placeLines(item.project.name, item.v.version)).contextMenu { VersionMenu(model: model, id: item.id) }
      }
    }
  }
  private func title(_ item: Item) -> some View {
    // The row is 360 less its paddings and the checkmark. Either name lends the other what it does not need.
    let room: CGFloat = 300 - (item.place.isEmpty ? 0 : PlaceSuffix.gap), wide = measure(item.place, Tokens.label.ns), name = measure(item.v.version.name)
    let version = min(name, item.place.isEmpty ? room : max(132, room - min(wide, 164)))
    return HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(item.v.version.name).frame(width: version, alignment: .leading)
      if !item.place.isEmpty { PlaceSuffix(label: item.place, width: min(wide, room - version)) }
    }.lineLimit(1).truncationMode(.middle)
  }
  private func detail(_ v: VersionSummary) -> String {
    v.resolved > 0 ? "\(v.resolved) \(v.resolved == 1 ? "fix" : "fixes") to review" : "\(v.reviewed) of \(v.screens) reviewed"
  }
  private func go(_ i: Item) { model.switcherOpen = false; if i.id != model.ws?.version.id { model.show(version: i.id) } }
}

struct TitleButton: View {
  @Bindable var model: AppModel
  var maxWidth: CGFloat
  var body: some View {
    if let s = model.screen {
      Button { model.screenListOpen.toggle() } label: {
        // The state is what tells two captures of one screen apart, so it is the last thing to shrink. The flow goes first.
        let flow = model.flow(of: s)?.name ?? "", room = max(120, maxWidth) - 20 - 6 - 14
        let state = s.state.isEmpty ? 0 : min(measure(s.state), max(100, room - measure(s.title + ",") - 4))
        let title = min(measure(s.title + (state > 0 ? "," : "")), room - (state > 0 ? state + 3 : 0))
        let left = room - title - (state > 0 ? state + 3 : 0) - 18, showFlow = !flow.isEmpty && left >= min(88, measure(flow))
        HStack(spacing: 6) {
          if showFlow {
            Text(flow).foregroundStyle(Tokens.subtle.color).frame(width: min(measure(flow), left), alignment: .leading)
            Text("/").foregroundStyle(Tokens.muted.color)
          }
          HStack(spacing: 3) {
            Text(s.title + (state > 0 ? "," : "")).frame(width: title, alignment: .leading)
            if state > 0 { Text(s.state).frame(width: state, alignment: .leading) }
          }
          Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium)).foregroundStyle(Tokens.subtle.color).padding(.leading, 2)
        }.lineLimit(1).truncationMode(.middle)
      }
      .buttonStyle(Quiet(active: model.screenListOpen)).fixedSize()
      .help(tip(s))
      .popover(isPresented: $model.screenListOpen, arrowEdge: .bottom) { ScreenList(model: model) }
      .contextMenu {
        Button("Mark as not reviewed") { model.setVerdict(.unreviewed, on: s.id) }
        Button("Mark as needs work") { model.setVerdict(.needsWork, on: s.id) }
        Button("Add screen note") { model.addScreenNote() }
        Divider()
        Button("Delete screen\u{2026}") { model.ask(delete: s.id) }
      }
    }
  }
  private func tip(_ s: Screen) -> String {
    [(model.flow(of: s).map { "\($0.name) / " } ?? "") + s.fullTitle, s.description, s.device, s.latest.map { "\($0.width) x \($0.height) px" } ?? "", s.source].filter { !$0.isEmpty }.joined(separator: "\n")
  }
}

struct ScreenList: View {
  let model: AppModel
  @State private var query = ""
  struct Item: Identifiable { var id: String; var n: Int; var screen: Screen; var heading: String?; var flow: String? }
  private var items: [Item] {
    var last: String?? = nil
    return model.reviewable.enumerated().compactMap { i, s in
      let flow = model.flow(of: s)?.name
      guard query.isEmpty || "\(i + 1) \(flow ?? "") \(s.fullTitle)".localizedCaseInsensitiveContains(query) else { return nil }
      let head = last == .some(flow) ? nil : flow ?? (model.ws?.flows.isEmpty ?? true ? nil : "Other screens")
      last = .some(flow)
      return Item(id: s.id, n: i + 1, screen: s, heading: head, flow: flow == nil ? nil : s.flowId)
    }
  }
  var body: some View {
    let rows = items, height = CGFloat(rows.count * 32 + rows.count { $0.heading != nil } * 27)
    return VStack(spacing: 0) {
      Picker(prompt: "Find a screen", none: "No matching screens", query: $query, rows: rows, current: model.screenId, height: min(340, height), pick: go) { item, lit in
        VStack(alignment: .leading, spacing: 0) {
          if let h = item.heading {
            Text(h).face(Tokens.label).foregroundStyle(Tokens.subtle.color).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading).frame(height: 24, alignment: .bottomLeading).padding(.bottom, 3).contentShape(Rectangle())
              .contextMenu {
                if let f = item.flow {
                  Button("Add flow note") { model.screenListOpen = false; model.addFlowNote(f) }
                  Divider()
                  Button("Delete flow\u{2026}") { model.ask(delete: f) }
                }
              }
          }
          PickRow(lit: lit, run: { go(item) }) {
            HStack(spacing: 8) {
              Text("\(item.n)").face(Tokens.counter).foregroundStyle(Tokens.subtle.color).frame(width: 24, alignment: .trailing)
              Text(item.screen.title).lineLimit(1)
              if !item.screen.state.isEmpty { Text(item.screen.state).foregroundStyle(Tokens.subtle.color).lineLimit(1) }
              if item.screen.latest?.kind == .video { Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(Tokens.subtle.color) }
              Spacer(minLength: 4)
              StandingMark(standing: model.standing(item.screen))
            }.frame(height: 32)
          }
          .contextMenu {
            Button("Open") { go(item) }
            Divider()
            Button("Delete screen\u{2026}") { model.ask(delete: item.id) }
          }
        }
      }
      if model.reviewable.contains(where: { $0.verdict == .unreviewed && $0.id != model.screenId }) {
        Rectangle().fill(Tokens.rule.color).frame(height: 1)
        Button("Next unreviewed") { model.screenListOpen = false; model.nextUnreviewed() }.buttonStyle(Quiet()).padding(8)
      }
    }
    .frame(width: 320).opaque()
  }
  private func go(_ i: Item) { model.screenListOpen = false; model.go(to: i.id) }
}

struct StandingMark: View {
  var standing: Standing
  var body: some View {
    Group {
      switch standing {
      case .unreviewed: Image(systemName: "circle").foregroundStyle(Tokens.muted.color).accessibilityLabel("Not reviewed")
      case .good: Image(systemName: "checkmark").foregroundStyle(Tokens.good.color).accessibilityLabel("Looks good")
      case .needsWork: Image(systemName: "text.bubble").foregroundStyle(Tokens.accent.color).accessibilityLabel("Needs work")
      case .fix: Image(systemName: "text.bubble").foregroundStyle(Tokens.pending.color).accessibilityLabel("Fix to review")
      }
    }.font(.system(size: 12)).frame(width: 16)
  }
}

// MARK: - Tools

/// What a tool is for, beside the tools. macOS's own tooltips are slow, and only had room for a name.
@MainActor @Observable final class ToolTips {
  private(set) var shown: String?
  @ObservationIgnored private var over: String?
  @ObservationIgnored private var wait: Task<Void, Never>?
  @ObservationIgnored private var warmUntil = Date.distantPast

  func enter(_ id: String) {
    over = id
    wait?.cancel()
    if shown != nil || Date() < warmUntil { shown = id; return }
    wait = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      if !Task.isCancelled, let self, self.over == id { self.shown = id }
    }
  }
  func leave(_ id: String) {
    guard over == id else { return }
    over = nil
    wait?.cancel()
    // Long enough to cross the gap to the next tool.
    wait = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(60))
      if !Task.isCancelled { self?.close(warm: true) }
    }
  }
  /// After a click, a key or a switch to another app. Comes back when the pointer does.
  func dismiss() { over = nil; wait?.cancel(); close(warm: false) }
  private func close(warm: Bool) {
    warmUntil = warm && shown != nil ? Date().addingTimeInterval(0.25) : .distantPast
    shown = nil
  }
}

struct ToolTip: View {
  var title: String, key: String, detail: String
  var body: some View {
    let head = measure(title) + 16 + measure(key, Tokens.caption.ns), width = min(240 - 24, max(head, measure(detail, Tokens.label.ns)))
    VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(title).face(Tokens.control)
        Spacer(minLength: 16)
        Text(key).face(Tokens.caption).foregroundStyle(Tokens.subtle.color)
      }
      Text(detail).face(Tokens.label).foregroundStyle(Tokens.subtle.color).lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(Tokens.ink.color).frame(width: width, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 9)
    .modifier(Floating(radius: Tokens.Radius.control, fill: Tokens.raised))
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct ToolPalette: View {
  @Bindable var model: AppModel
  private var tips: ToolTips { model.tips }
  var body: some View {
    VStack(spacing: 2) {
      tool(.select)
      rule
      ForEach([Tool.pin, .box, .ellipse, .arrow, .pen], id: \.self) { tool($0) }
      rule
      Button { model.marksHidden.toggle() } label: { Image(systemName: model.marksHidden ? "eye.slash" : "eye").font(.system(size: 15)).frame(width: 32, height: 32) }
        .buttonStyle(Quiet(square: true)).accessibilityLabel(model.marksHidden ? "Show marks" : "Hide marks")
        .modifier(Tipped(tips: tips, id: "marks", title: model.marksHidden ? "Show marks" : "Hide marks", key: "H", detail: model.marksHidden ? "Bring back your marks and pins." : "See the capture without annotations."))
    }
    .padding(6).frame(width: Tokens.Layout.rail).floating()
    .accessibilityElement(children: .contain).accessibilityLabel("Tools")
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in tips.dismiss() }
    .onDisappear { tips.dismiss() }
  }
  private var rule: some View { Rectangle().fill(Tokens.line.color).frame(width: 22, height: 1).padding(.vertical, 4) }
  private func tool(_ t: Tool) -> some View {
    let on = model.tool == t
    return Button { model.tool = t; model.marksHidden = false } label: {
      Image(systemName: t.symbol).font(.system(size: 16)).frame(width: 32, height: 32)
        .foregroundStyle(on ? Tokens.accent.color : Tokens.ink.color)
        .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).fill(on ? Tokens.tint.color : .clear))
    }
    .buttonStyle(Quiet(square: true)).accessibilityLabel(t.title).accessibilityAddTraits(on ? .isSelected : [])
    .modifier(Tipped(tips: tips, id: t.rawValue, title: t.title, key: t.key.uppercased(), detail: t.detail))
  }
}

private struct Tipped: ViewModifier {
  let tips: ToolTips
  var id: String, title: String, key: String, detail: String
  func body(content: Content) -> some View {
    content
      .onHover { $0 ? tips.enter(id) : tips.leave(id) }
      .simultaneousGesture(TapGesture().onEnded { tips.dismiss() })
      .accessibilityHint(detail)
      .overlay(alignment: .leading) {
        ZStack { if tips.shown == id { ToolTip(title: title, key: key, detail: detail).fixedSize().transition(.opacity) } }
          .frame(width: 0, alignment: .leading).offset(x: 32 + 6 + 8)
          .animation(.easeOut(duration: tips.shown == nil ? 0.08 : 0.1), value: tips.shown)
      }
      .zIndex(tips.shown == id ? 1 : 0)
  }
}

struct ZoomCorner: View {
  let model: AppModel
  var body: some View {
    HStack(spacing: 0) {
      Button { model.canvas?.zoom(by: 0.8) } label: { Image(systemName: "minus").font(.system(size: 13)) }.buttonStyle(Quiet(square: true)).help("Zoom out (⌘−)").accessibilityLabel("Zoom out")
      Menu {
        Button("Fit") { model.canvas?.fit() }
        if model.mode == .screen { Button("Fit width") { model.canvas?.fitWidthCommand() } }
        Button("Actual size") { model.canvas?.actualSize() }
      } label: { Text(model.zoomText).face(Tokens.counter) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 46).accessibilityLabel("Zoom, \(model.zoomText)")
      Button { model.canvas?.zoom(by: 1.25) } label: { Image(systemName: "plus").font(.system(size: 13)) }.buttonStyle(Quiet(square: true)).help("Zoom in (⌘+)").accessibilityLabel("Zoom in")
    }.foregroundStyle(Tokens.subtle.color).modifier(Legible(on: model.mode == .map))
  }
}

/// On the map, captures can slide under the corner controls.
struct Legible: ViewModifier {
  var on: Bool
  func body(content: Content) -> some View {
    content.background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).fill(Tokens.desk.color.opacity(on ? 0.88 : 0)))
  }
}

// MARK: - Navigator

struct Dock<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View { HStack(spacing: 2) { content }.padding(6).frame(height: 44).floating() }
}

struct Navigator: View {
  @Bindable var model: AppModel
  var body: some View {
    let list = model.reviewable
    let i = model.index ?? 0
    Dock {
      if list.count > 1 {
        Button { model.step(-1) } label: { Image(systemName: "chevron.left").font(.system(size: 12, weight: .medium)) }
          .buttonStyle(Quiet(square: true)).disabled(i == 0).help("Previous screen (←)").accessibilityLabel("Previous screen")
        Button { model.screenListOpen = true } label: {
          VStack(spacing: 5) {
            HStack(spacing: 4) {
              Text("\(i + 1)")
              Text("of \(list.count)").foregroundStyle(Tokens.subtle.color)
            }.face(Tokens.counter)
            ReviewStrip(standings: list.map(model.standing), current: i)
          }.frame(width: 116)
        }
        .buttonStyle(.plain).help(summary(list)).accessibilityLabel("Screen \(i + 1) of \(list.count). \(summary(list))")
        Button { model.step(1) } label: { Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium)) }
          .buttonStyle(Quiet(square: true)).disabled(i >= list.count - 1).help("Next screen (→)").accessibilityLabel("Next screen")
        Rectangle().fill(Tokens.line.color).frame(width: 1, height: 20).padding(.horizontal, 4)
      }
      let good = model.screen?.verdict == .good
      Button { model.looksGood() } label: { SymbolLabel(title: "Looks good", symbol: "checkmark") }
        .buttonStyle(Quiet()).foregroundStyle(good ? Tokens.good.color : Tokens.ink.color).help("Looks good, go to the next screen (G)")
        .accessibilityAddTraits(good ? .isSelected : [])
    }
  }
  private func summary(_ l: [Screen]) -> String {
    let done = l.filter { $0.verdict != .unreviewed }.count, work = l.filter { model.standing($0) == .needsWork }.count
    return "\(done) of \(l.count) reviewed, \(work) need work, \(l.count - done) left"
  }
}

/// Progress through the whole review in a hundred points.
struct ReviewStrip: View {
  var standings: [Standing]
  var current: Int
  var body: some View {
    Canvas { ctx, size in
      let n = standings.count, y = size.height / 2
      func color(_ s: Standing) -> Color {
        switch s { case .unreviewed: Tokens.line.color; case .good: Tokens.good.color; case .needsWork: Tokens.accent.color; case .fix: Tokens.pending.color }
      }
      if n <= 16 {
        let w = (size.width - 6 - CGFloat(n - 1) * 3) / CGFloat(n)
        for (i, s) in standings.enumerated() {
          let r = CGRect(x: 3 + CGFloat(i) * (w + 3), y: y - 1.5, width: w, height: 3)
          ctx.fill(Path(roundedRect: r, cornerRadius: 1.5), with: .color(color(s)))
          if i == current { ctx.stroke(Path(roundedRect: r.insetBy(dx: -2.5, dy: -2.5), cornerRadius: 4), with: .color(Tokens.ink.color), lineWidth: 1) }
        }
        return
      }
      let bins = min(50, n), w = (size.width - 6) / CGFloat(bins)
      for b in 0..<bins {
        let part = standings[(b * n / bins)..<max(b * n / bins + 1, (b + 1) * n / bins)]
        let r = CGRect(x: 3 + CGFloat(b) * w, y: y - 1.5, width: w + 0.3, height: 3)
        ctx.fill(Path(r), with: .color(Tokens.line.color))
        if part.contains(.fix) { ctx.fill(Path(r), with: .color(Tokens.pending.color)) } else if part.contains(.needsWork) { ctx.fill(Path(r), with: .color(Tokens.accent.color)) } else {
          let k = CGFloat(part.filter { $0 == .good }.count) / CGFloat(part.count)
          ctx.fill(Path(CGRect(x: r.minX, y: r.minY, width: r.width * k, height: 3)), with: .color(Tokens.good.color))
        }
      }
      let x = 3 + (size.width - 6) * (CGFloat(current) + 0.5) / CGFloat(n)
      ctx.fill(Path(roundedRect: CGRect(x: x - 1, y: y - 4.5, width: 2, height: 9), cornerRadius: 1), with: .color(Tokens.ink.color))
    }
    .frame(width: 106, height: 9).accessibilityHidden(true)
  }
}

struct FixDock: View {
  let model: AppModel
  var body: some View {
    if let n = model.fixNote {
      Dock {
        Button("Reopen") { model.reopen(n.id) }.buttonStyle(Quiet()).help("Send it back to the agent (⇧⌘R)")
        Button { model.accept(n.id) } label: { SymbolLabel(title: "Accept fix", symbol: "checkmark") }.buttonStyle(Primary()).help("Accept fix (⌘↩)")
      }.disabled(!model.canDecide)
    }
  }
}
