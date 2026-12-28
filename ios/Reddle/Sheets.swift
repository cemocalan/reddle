import ReddleCore
import ReddleLink
import SwiftUI

/// A sheet with its title on the left and a way out on the right.
struct SheetFrame<C: View>: View {
  var title: String
  @ViewBuilder var content: () -> C
  @Environment(\.dismiss) private var dismiss
  init(_ title: String, @ViewBuilder content: @escaping () -> C) { (self.title, self.content) = (title, content) }
  var body: some View {
    NavigationStack {
      content().background(Tokens.raised.color).navigationTitle(title).toolbarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close \(title)", systemImage: "xmark") { dismiss() }.tint(Tokens.ink.color) } }
    }.presentationDragIndicator(.visible)
  }
}

extension View {
  /// The same order wherever a menu opens, and quiet symbols in it.
  func menuLook() -> some View { menuOrder(.fixed).tint(Tokens.ink.color) }
  /// Every sheet of the workspace. One at a time.
  func sheets(_ stage: Stage) -> some View {
    sheet(item: Binding { stage.sheet } set: { stage.sheet = $0 }) { s in
      Group {
        switch s {
        case .projects: ProjectsSheet(stage: stage)
        case .screens: ScreensSheet(stage: stage)
        case .connection: ConnectionSheet(stage: stage)
        case .handOff: HandOffSheet(stage: stage)
        case .download: DownloadSheet(stage: stage)
        case .downloads: DownloadsSheet(stage: stage)
        case .notes(let scope): NotesSheet(stage: stage, scope: scope)
        case .note(let id): NoteSheet(stage: stage, id: id)
        case .pile(let ids): PileSheet(stage: stage, ids: ids)
        case .pick(let p): PickSheet(stage: stage, what: p)
        case .reopen(let id): ReopenSheet(stage: stage, id: id)
        }
      }.tint(Tokens.accent.color)
    }
  }
}

/// A note opened from its number on the capture, with the capture still in view above it.
private struct NoteSheet: View {
  let stage: Stage, id: String
  @State private var height = PresentationDetent.fraction(0.5)
  var body: some View {
    NavigationStack { NoteDetail(stage: stage, id: id) }
      .presentationDetents(stage.halfSheet ? [.fraction(0.5), .large] : [.large], selection: $height).presentationDragIndicator(.visible)
      .presentationBackgroundInteraction(.disabled)
      .onAppear { height = stage.halfSheet ? .fraction(0.5) : .large }
      .onDisappear { if stage.sheet == nil { stage.halfSheet = false } }
  }
}

// MARK: projects and screens

struct ProjectsSheet: View {
  let stage: Stage
  @State private var find = ""
  var body: some View {
    let all = (stage.desk.library ?? []).sorted { $0.lastActivity > $1.lastActivity }
    let hits = all.compactMap { p -> (ProjectSummary, [VersionSummary])? in
      let v = p.versions.sorted { $0.lastActivity > $1.lastActivity }.filter { matches(p, $0) }
      return v.isEmpty ? nil : (p, v)
    }
    SheetFrame("Projects") {
      List {
        ForEach(hits, id: \.0.id) { p, versions in
          Section(p.project.name) { ForEach(versions) { v in row(p, v) } }
        }
        if hits.isEmpty { Text(all.isEmpty ? "No projects yet" : "No matching versions").face(Tokens.body).foregroundStyle(Tokens.subtle.color).listRowBackground(Color.clear).listRowSeparator(.hidden) }
      }
      .listStyle(.plain).scrollContentBackground(.hidden)
      .searchable(text: $find, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a project or version")
    }
  }
  private func matches(_ p: ProjectSummary, _ v: VersionSummary) -> Bool {
    let q = find.trimmingCharacters(in: .whitespaces)
    if q.isEmpty { return true }
    return ([p.project.name, v.version.name] + v.version.places.flatMap { [$0.branch, $0.commit, $0.folder] }).contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
  }
  private func row(_ p: ProjectSummary, _ v: VersionSummary) -> some View {
    let here = v.id == stage.review.ws?.version.id
    return Button {
      stage.sheet = nil
      stage.openVersion(v.id)
    } label: {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(v.version.name).face(Tokens.title).foregroundStyle(Tokens.ink.color)
            if let b = v.version.placeLabel(among: p.versions.map(\.version), full: true) { Text("\u{00B7}"); Text(b).lineLimit(1).truncationMode(.middle) }
          }.face(Tokens.label).foregroundStyle(Tokens.subtle.color)
          HStack(spacing: 6) {
            Text("\(v.reviewed) of \(v.screens) reviewed")
            if v.resolved > 0 { Text("\u{00B7}"); Text("\(Say.count(v.resolved, "fix")) to review").foregroundStyle(Tokens.pending.color) }
          }.face(Tokens.label).foregroundStyle(Tokens.subtle.color)
        }
        Spacer(minLength: 0)
        if here { Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(Tokens.ink.color).accessibilityLabel("Open now") }
      }.frame(minHeight: 48).padding(.vertical, 8).contentShape(.rect)
    }.buttonStyle(.plain).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)).listRowSeparatorTint(Tokens.rule.color).accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
  }
}

struct ScreensSheet: View {
  let stage: Stage
  @State private var find = ""
  @State private var searching = false
  @Environment(\.verticalSizeClass) private var height
  /// The keyboard leaves a phone on its side room for one or two rows. They are all for what was found.
  private var cramped: Bool { searching && height == .compact }
  private struct Row: Identifiable { var number: Int; var screen: Screen; var id: String { screen.id } }
  var body: some View {
    let ws = stage.review.ws, rows = stage.review.reviewable.enumerated().map { Row(number: $0 + 1, screen: $1) }.filter(matches)
    let groups = Dictionary(grouping: rows) { $0.screen.flowId ?? "" }
    let order = rows.map { $0.screen.flowId ?? "" }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    SheetFrame("Screens") {
      ScrollViewReader { scroll in
        List {
          if cramped { ForEach(rows) { row($0) } }
          ForEach(cramped ? [] : order, id: \.self) { f in
            Section(ws?.flows.first { $0.id == f }?.name ?? (order.count > 1 ? "Other screens" : "")) { ForEach(groups[f] ?? []) { row($0) } }
          }
          if rows.isEmpty { Text("No matching screens").face(Tokens.body).foregroundStyle(Tokens.subtle.color).listRowBackground(Color.clear).listRowSeparator(.hidden) }
        }
        // A capture that is zoomed cannot be swiped away, and a phone on its side has no arrows for that.
        .toolbar {
          if height == .compact {
            ToolbarItemGroup(placement: .topBarLeading) {
              Button("Previous screen", systemImage: "chevron.left") { stage.sheet = nil; stage.step(-1) }.tint(Tokens.ink.color).disabled(stage.review.neighbour(-1) == nil)
              Button("Next screen", systemImage: "chevron.right") { stage.sheet = nil; stage.step(1) }.tint(Tokens.ink.color).disabled(stage.review.neighbour(1) == nil)
            }
          }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).onAppear { stage.review.screenId.map { scroll.scrollTo($0, anchor: .center) } }
      }
      .searchable(text: $find, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a screen")
      .safeAreaInset(edge: .bottom, spacing: 0) {
        // Someone who types a name wants that screen, not the next one.
        if !searching {
          Button { if let s = stage.review.nextUnreviewed { stage.sheet = nil; stage.go(to: s.id) } } label: { Label("Next unreviewed", systemImage: "arrow.right.circle") }
            .buttonStyle(.main).disabled(stage.review.nextUnreviewed == nil).padding(.horizontal, 20).padding(.vertical, 8).background(Tokens.raised.color)
        }
      }
    }
  }
  private func matches(_ r: Row) -> Bool {
    let q = find.trimmingCharacters(in: .whitespaces)
    if q.isEmpty { return true }
    return ["\(r.number)", stage.review.ws?.flow(of: r.screen)?.name ?? "", r.screen.title, r.screen.state].contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
  }
  private func row(_ r: Row) -> some View {
    let s = r.screen, here = s.id == stage.review.screenId, st = stage.review.ws?.standing(s) ?? .unreviewed
    let second = [cramped ? stage.review.ws?.flow(of: s)?.name ?? "" : "", s.state].filter { !$0.isEmpty }.joined(separator: ", ")
    return Button { stage.sheet = nil; stage.go(to: s.id) } label: {
      HStack(spacing: 0) {
        Text("\(r.number)").face(Tokens.counter).foregroundStyle(Tokens.subtle.color).frame(minWidth: 32, alignment: .leading)
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 6) {
            Text(s.title).face(Tokens.title).foregroundStyle(Tokens.ink.color)
            if s.latest?.kind == .video { Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(Tokens.subtle.color).accessibilityLabel("Video") }
          }
          if !second.isEmpty { Text(second).face(Tokens.label).foregroundStyle(Tokens.subtle.color) }
        }
        Spacer(minLength: 8)
        Image(systemName: st == .fix ? "checkmark.circle" : s.verdict.symbol).font(.system(size: 20)).foregroundStyle(st == .fix ? Tokens.pending.color : s.verdict.colour).accessibilityLabel(st == .fix ? "Fix to review" : s.verdict.title)
      }.frame(minHeight: cramped ? 52 : 60).contentShape(.rect)
    }
    .buttonStyle(.plain).listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)).listRowBackground(here ? Tokens.inset.color : .clear).listRowSeparatorTint(Tokens.rule.color)
    .accessibilityElement(children: .combine).accessibilityAddTraits(here ? [.isButton, .isSelected] : .isButton)
    .contextMenu {
      let n = stage.review.ws?.notes(on: s.id).filter { !$0.isEmpty && $0.status != .closed }.count ?? 0
      Button("Notes on this screen", systemImage: "text.bubble") { stage.sheet = .notes(scope: .screen(s.id)) }.disabled(n == 0)
    }
  }
}

// MARK: small lists

/// Notes that sit on the same spot.
private struct PileSheet: View {
  let stage: Stage, ids: [String]
  var body: some View {
    SheetFrame(Say.count(ids.count, "note")) {
      List(ids.compactMap(stage.review.note)) { n in
        Button { stage.halfSheet = true; stage.review.selected = n.id; stage.sheet = .note(n.id) } label: {
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Review.number(n.id)).face(Tokens.title).foregroundStyle(Tokens.accent.color)
            Text(n.body.isEmpty ? "Marked area" : String(n.body.prefix(48))).face(Tokens.body).foregroundStyle(Tokens.ink.color).lineLimit(2)
          }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }.buttonStyle(.plain).listRowBackground(Color.clear)
      }.listStyle(.plain).scrollContentBackground(.hidden)
    }.presentationDetents([.medium, .large])
  }
}

/// Which flow or link a new note is about.
private struct PickSheet: View {
  let stage: Stage, what: Sheet.Pick
  var body: some View {
    SheetFrame(what == .flow ? "Add flow note" : "Add link note") {
      List {
        if let ws = stage.review.ws {
          if what == .flow { ForEach(ws.flows) { f in row(f.name) { stage.addNote(flow: f.id) } } } else {
            ForEach(ws.links) { l in row(ws.ends(of: l), l.label) { stage.addNote(link: l.id) } }
          }
        }
      }.listStyle(.plain).scrollContentBackground(.hidden)
    }.presentationDetents([.medium, .large])
  }
  private func row(_ title: String, _ more: String = "", _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      VStack(alignment: .leading, spacing: 0) {
        Text(title).face(Tokens.title).foregroundStyle(Tokens.ink.color)
        if !more.isEmpty { Text(more).face(Tokens.label).foregroundStyle(Tokens.subtle.color) }
      }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
    }.buttonStyle(.plain).listRowBackground(Color.clear)
  }
}

// MARK: hand off and download

struct HandOffSheet: View {
  let stage: Stage
  enum Which: String, CaseIterable { case open = "All open notes", changed = "Changed since last handoff" }
  @State private var which: Which?
  @State private var busy = false
  @State private var problem: String?
  @State private var sharing: Remote.Prompt?
  private var review: Review { stage.review }

  private func notes(_ w: Which) -> [Note] { (review.ws?.notes ?? []).filter { !$0.isEmpty && (w == .open ? $0.needsAgent : $0.isChanged) } }
  private var chosen: Which { which ?? (review.ws?.lastHandoff != nil && !notes(.changed).isEmpty ? .changed : .open) }

  var body: some View {
    SheetFrame("Hand off notes") {
      VStack(alignment: .leading, spacing: 0) {
        Text("\(review.ws?.project.name ?? "") \(review.ws?.version.name ?? "")").face(Tokens.label).foregroundStyle(Tokens.subtle.color).padding(.bottom, 8)
        ForEach(Which.allCases, id: \.self) { w in
          let n = notes(w).count
          Button { which = w } label: {
            HStack {
              VStack(alignment: .leading, spacing: 0) {
                Text(w.rawValue).face(Tokens.title).foregroundStyle(Tokens.ink.color)
                Text(n > 0 ? Say.count(n, "note") : w == .open ? "No open notes" : "No changes since last handoff").face(Tokens.label).foregroundStyle(Tokens.subtle.color)
              }
              Spacer()
              if chosen == w { Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(Tokens.accent.color) }
            }.frame(minHeight: 56).contentShape(.rect)
          }.buttonStyle(.plain).accessibilityAddTraits(chosen == w ? .isSelected : [])
          Divider().overlay(Tokens.rule.color)
        }
        Text("Agents can read your notes without this. The prompt tells one where to start.").face(Tokens.label).foregroundStyle(Tokens.subtle.color).padding(.top, 12)
        Spacer(minLength: 16)
        if let line { Text(line).face(Tokens.label).foregroundStyle(problem == nil ? Tokens.subtle.color : Tokens.accent.color).padding(.bottom, 8) }
        ViewThatFits(in: .horizontal) { HStack(spacing: 12) { buttons }; VStack(spacing: 12) { buttons } }
      }.padding(.horizontal, 20).padding(.bottom, 8)
    }
    .presentationDetents([.medium, .large]).interactiveDismissDisabled(busy)
    .sheet(item: $sharing) { p in ShareSheet(text: p.prompt) { done in sharing = nil; if done { sent(p, "Prompt shared") } }.presentationDetents([.medium, .large]) }
  }
  private var line: String? {
    if let problem { return problem }
    if stage.desk.isAway { return "Connect to your Mac to hand off notes" }
    if stage.desk.unsent > 0 { return "Waiting for changes to sync" }
    return busy ? "Preparing notes\u{2026}" : nil
  }
  @ViewBuilder private var buttons: some View {
    let off = busy || notes(chosen).isEmpty || stage.desk.reach != .live || stage.desk.unsent > 0
    Button { get { sharing = $0 } } label: { Label("Share", systemImage: "square.and.arrow.up") }.buttonStyle(SecondButton()).disabled(off)
    Button { get { UIPasteboard.general.string = $0.prompt; sent($0, "Prompt copied") } } label: { Label("Copy prompt", systemImage: "doc.on.doc") }.buttonStyle(.main).disabled(off)
  }
  private func get(_ then: @escaping (Remote.Prompt) -> Void) {
    (busy, problem) = (true, nil)
    Task {
      do { then(try await stage.desk.handOff(notes(chosen).map(\.id), scope: chosen.rawValue)) } catch { problem = "Couldn\u{2019}t prepare notes. Try again." }
      busy = false
    }
  }
  private func sent(_ p: Remote.Prompt, _ text: String) {
    stage.desk.perform(.sent(handoff: p.handoff, notes: p.notes, at: p.at))
    stage.sheet = nil
    review.say(text)
  }
}
extension Remote.Prompt: @retroactive Identifiable { public var id: String { handoff } }

private struct ShareSheet: UIViewControllerRepresentable {
  var text: String, done: (Bool) -> Void
  func makeUIViewController(context: Context) -> UIActivityViewController {
    let v = UIActivityViewController(activityItems: [text], applicationActivities: nil)
    v.completionWithItemsHandler = { _, ok, _, _ in done(ok) }
    return v
  }
  func updateUIViewController(_ v: UIActivityViewController, context: Context) {}
}
