import ReddleCore
import SwiftUI

/// What Manage projects shows. It lives outside the view so a question can cover the list without losing its place.
@MainActor @Observable final class Manager {
  enum Tab: String, CaseIterable { case projects = "Projects", deleted = "Deleted" }
  /// A name being typed: a new one, or one to restore something under because its own is taken.
  struct Naming: Equatable { var ref: String; var text: String; var error: String?; var restoring = false }

  var tab: Tab = .projects
  var query: [Tab: String] = [:]
  var expanded: Set<String> = []
  var cursor: [Tab: String] = [:]
  var naming: Naming?
  var question: Question?
}

/// Something about to be deleted, and what goes with it.
struct Question: Identifiable, Equatable {
  var refs: [String]
  var kind: Removed.Kind
  var name: String
  var project: String
  /// Where it was, under a question that covers the list.
  var place = ""
  var contents: Contents
  var forever = false
  /// The kind, with the id when nothing else tells it from another one.
  var called: String?
  /// How many of them an agent archived.
  var archived = 0
  var id: String { refs.joined(separator: " ") }

  var title: String {
    if forever { return refs.count == 1 ? "Delete \(called ?? kind.word) \u{201C}\(name)\u{201D} for good?" : "Delete all \(refs.count) items for good?" }
    return "Delete \(kind.word) \u{201C}\(name)\u{201D}\(kind == .version ? " from \(project)" : "")?"
  }
  var counts: String { contents.line(refs.count > 1 ? nil : kind) }
  var button: String { forever ? "Delete for good" : "Delete \(kind.word)" }
}

extension Removed.Kind {
  var word: String { rawValue }
}

extension Contents {
  /// "3 versions · 18 screens · 7 notes", without the levels this kind does not have.
  func line(_ kind: Removed.Kind?) -> String {
    var out: [String] = []
    if kind == .project || kind == nil && versions > 0 { out.append(counted(versions, "version")) }
    if [.project, .version, .flow, nil].contains(kind) { out.append(counted(screens, "screen")) }
    out.append(notes == 0 ? "No notes" : counted(notes, "note"))
    return out.joined(separator: " \u{00B7} ")
  }
}

func counted(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }
func sized(_ bytes: Int64) -> String { bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

private func day(_ ms: Int64, year: Bool = true) -> String {
  let d = Date(timeIntervalSince1970: Double(ms) / 1000), cal = Calendar.current
  if cal.isDateInToday(d) { return "Today" }
  if cal.isDateInYesterday(d) { return "Yesterday" }
  let short = !year && cal.isDate(d, equalTo: Date(), toGranularity: .year)
  return short ? d.formatted(.dateTime.day().month(.abbreviated)) : d.formatted(.dateTime.day().month(.abbreviated).year())
}
func clock(_ ms: Int64) -> String { Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .omitted, time: .shortened) }
func moment(_ ms: Int64) -> String { Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .long, time: .shortened) }

// MARK: - The question

struct QuestionView: View {
  let model: AppModel
  var q: Question
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(q.title).face(Tokens.heading).fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 8) {
        if q.refs.count == 1, !q.place.isEmpty { Text(q.place) }
        Text(q.counts)
      }.face(Tokens.label).foregroundStyle(Tokens.subtle.color).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
      VStack(alignment: .leading, spacing: 8) {
        if q.forever {
          if let n = q.contents.earlier, n > 0 { Text(q.refs.count == 1 ? "These totals include \(counted(n, "item")) deleted or archived earlier." : "These totals include \(counted(n, "more item")) inside them, deleted or archived earlier.") }
          warnings
          let free = q.refs.count == 1 ? model.usage?.freed[q.refs[0]] : model.usage?.allFreed
          Text("This removes the files, notes and backup copies from Reddle\(free.map { $0 > 0 ? " and frees \(sized($0))" : "" } ?? ""). You can\u{2019}t undo this.")
        } else {
          Text("Includes all screenshots and videos. You can put it back from Deleted\(model.managing ? "" : " in Manage projects").")
          if q.contents.takes != nil { Text("This is the last version. The project will also move to Deleted.") }
          warnings
        }
      }.face(Tokens.body).fixedSize(horizontal: false, vertical: true).padding(.top, q.forever ? 8 : 12)
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        if model.erasing { ProgressView().controlSize(.small); Text("Deleting\u{2026}").foregroundStyle(Tokens.subtle.color).padding(.trailing, 8) }
        Button("Cancel") { model.question = nil }.buttonStyle(Quiet()).keyboardShortcut(.defaultAction)
        // Without the destructive role: macOS then ignores the click in a window that is not in front.
        Button(q.button) { model.confirm(q) }.buttonStyle(Destructive())
      }.disabled(model.erasing).padding(.top, 20)
    }
    .background(Button("") { model.question = nil }.keyboardShortcut(.cancelAction).opacity(0).disabled(model.erasing).accessibilityHidden(true))
    .frame(width: 372)
  }
  @ViewBuilder private var warnings: some View {
    Group {
      if q.contents.inProgress > 0 { Text("\(counted(q.contents.inProgress, "note")) \(q.contents.inProgress == 1 ? "is" : "are") in progress with an agent.") }
      if q.archived > 0, q.refs.count > 1 { Text("\(q.archived) of these \(q.archived == 1 ? "was" : "were") archived by an agent.") }
    }.foregroundStyle(Tokens.pending.color)
  }
}

/// The question on its own, asked from the canvas or a list.
struct QuestionSheet: View {
  let model: AppModel
  @State var q: Question
  var body: some View {
    QuestionView(model: model, q: model.asking ?? q)
      .padding(24).frame(width: 420).background(Tokens.surface.color).foregroundStyle(Tokens.ink.color).face(Tokens.control).tint(Tokens.accent.color)
      .onDisappear { model.canvas?.takeFocus() }
  }
}

// MARK: - Menus shared with the switcher

struct ProjectMenu: View {
  let model: AppModel, id: String
  var body: some View {
    Button("Rename project\u{2026}") { model.startNaming(id) }
    Divider()
    Button("Delete project\u{2026}") { model.ask(delete: id) }
  }
}
struct VersionMenu: View {
  let model: AppModel, id: String
  var body: some View {
    Button("Open") { model.leaveManaging(for: id) }
    Button("Rename version\u{2026}") { model.startNaming(id) }
    Divider()
    Button("Delete version\u{2026}") { model.ask(delete: id) }
  }
}

// MARK: - Manage projects

struct ManageSheet: View {
  @Bindable var model: AppModel
  @FocusState private var searching: Bool
  private var m: Manager { model.manager }

  private enum Entry: Identifiable {
    case project(ProjectSummary), version(ProjectSummary, VersionSummary), removed(Removed)
    var id: String { switch self { case .project(let p): p.id; case .version(_, let v): v.id; case .removed(let r): r.id } }
  }
  private var text: Binding<String> { Binding { m.query[m.tab] ?? "" } set: { m.query[m.tab] = $0 } }

  private func entries(_ tab: Manager.Tab) -> [Entry] {
    let q = (m.query[tab] ?? "").trimmingCharacters(in: .whitespaces)
    func hit(_ parts: String...) -> Bool { q.isEmpty || parts.joined(separator: " ").localizedCaseInsensitiveContains(q) }
    if tab == .deleted { return model.removed.filter { hit($0.name, $0.place) }.map(Entry.removed) }
    return model.library.flatMap { p -> [Entry] in
      let versions = p.versions.sorted { $0.lastActivity > $1.lastActivity }
      let on = versions.filter { hit(p.project.name, $0.version.name, $0.version.place?.branch ?? "", $0.version.place?.folder ?? "") }
      if on.isEmpty, !hit(p.project.name) { return [] }
      return [.project(p)] + (q.isEmpty ? m.expanded.contains(p.id) ? versions : [] : on).map { .version(p, $0) }
    }
  }

  var body: some View {
    ZStack {
      VStack(spacing: 0) {
        HStack {
          Text("Manage projects").face(Tokens.heading)
          Spacer()
          tabs
        }.frame(height: 32)
        search.padding(.top, 16)
        // Both lists stay alive, so each keeps its place.
        ZStack { ForEach(Manager.Tab.allCases, id: \.self) { t in list(t).opacity(t == m.tab ? 1 : 0).disabled(t != m.tab).accessibilityHidden(t != m.tab || m.question != nil) } }
          .frame(height: 360).background(Tokens.raised.color)
          .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).strokeBorder(Tokens.line.color, lineWidth: 1))
          .padding(.top, 8)
        footer.frame(height: 40).padding(.top, 16)
      }
      .background(Button("") { if m.naming != nil { m.naming = nil; searching = true } else { model.managing = false } }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true))
      .opacity(m.question == nil ? 1 : 0).disabled(m.question != nil)  // no accessibilityHidden here: when false, it brings back what is hidden inside
      if let q = m.question { QuestionView(model: model, q: q) }
    }
    .padding(24).frame(width: 744, height: 552).background(Tokens.surface.color).foregroundStyle(Tokens.ink.color).face(Tokens.control).tint(Tokens.accent.color)
    .onAppear { searching = m.naming == nil }
    .onChange(of: m.question == nil) { if m.question == nil { DispatchQueue.main.async { searching = true } } }
    .onDisappear { model.canvas?.takeFocus() }
  }

  private var tabs: some View {
    HStack(spacing: 2) {
      ForEach(Manager.Tab.allCases, id: \.self) { t in
        let on = m.tab == t
        Button { model.finishNaming(leaving: true); m.tab = t; searching = true } label: {
          Text(t.rawValue).face(Tokens.label).frame(maxWidth: .infinity).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Tokens.raised.color : .clear).shadow(color: .black.opacity(on ? 0.08 : 0), radius: 1, y: 0.5))
            .foregroundStyle(on ? Tokens.ink.color : Tokens.subtle.color).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
      }
    }.padding(2).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tokens.inset.color)).frame(width: 200)
  }

  private var search: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Tokens.subtle.color)
      TextField(m.tab == .projects ? "Find a project or version" : "Find a deleted item", text: text).textFieldStyle(.plain).focused($searching)
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.leftArrow) { fold(false) }
        .onKeyPress(.rightArrow) { fold(true) }
        .onSubmit { if let e = entries(m.tab).first(where: { $0.id == m.cursor[m.tab] }) { activate(e) } }
      if !text.wrappedValue.isEmpty {
        Button { text.wrappedValue = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }.buttonStyle(.plain).foregroundStyle(Tokens.muted.color).accessibilityLabel("Clear search")
      }
    }
    .padding(.horizontal, 10).frame(height: 32)
    .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).fill(Tokens.inset.color))
  }

  private func list(_ tab: Manager.Tab) -> some View {
    let rows = entries(tab), ids = rows.map(\.id), searched = !(m.query[tab] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(rows) { e in
            row(e, lit: m.cursor[tab] == e.id, searched: searched).id(e.id)
              .overlay(alignment: .bottom) { Rectangle().fill(Tokens.rule.color).frame(height: 1) }
          }
        }
      }
      .overlay { if rows.isEmpty { empty(tab, searched) } }
      .onChange(of: m.cursor[tab]) { if let id = m.cursor[tab] { proxy.scrollTo(id) } }
      .onChange(of: m.naming?.ref) { if let id = m.naming?.ref, ids.contains(id) { proxy.scrollTo(id, anchor: .center) } }
      .onAppear { if let id = m.naming?.ref ?? m.cursor[tab] { proxy.scrollTo(id, anchor: .center) } }
      .onChange(of: ids) { old, new in
        // The selected row is gone: take the nearest one that is left.
        guard let id = m.cursor[tab], !new.contains(id) else { return }
        let at = old.firstIndex(of: id) ?? 0, alive = Set(new)
        m.cursor[tab] = old[at...].first(where: alive.contains) ?? old[..<at].last(where: alive.contains)
      }
    }
  }

  @ViewBuilder private func empty(_ tab: Manager.Tab, _ searched: Bool) -> some View {
    VStack(spacing: 4) {
      Text(searched ? "No matches" : tab == .projects ? "No projects yet" : "No deleted items")
      if !searched, tab == .deleted { Text("Deleted projects and archived screens appear here.").face(Tokens.body).foregroundStyle(Tokens.subtle.color) }
    }
  }

  @ViewBuilder private func row(_ e: Entry, lit: Bool, searched: Bool) -> some View {
    let pick = {
      if m.naming?.ref != e.id { model.finishNaming(leaving: true) }
      m.cursor[m.tab] = e.id
    }
    switch e {
    case .project(let p):
      let open = searched || m.expanded.contains(p.id)
      let v = p.versions, sum = { (k: KeyPath<VersionSummary, Int>) in v.reduce(0) { $0 + $1[keyPath: k] } }
      let detail = ([v.isEmpty ? "No versions" : counted(v.count, "version")] + (v.isEmpty ? [] : progress(sum(\.reviewed), sum(\.screens), sum(\.open) + sum(\.inProgress)))).joined(separator: " \u{00B7} ")
      ManageRow(model: model, id: p.id, name: p.project.name, detail: detail, when: day(p.lastActivity), exact: moment(p.lastActivity), size: size(p.id), face: Tokens.title, lit: lit, open: v.isEmpty ? nil : open, tip: p.project.name,
        pick: { pick(); if !v.isEmpty, !searched { fold(p.id, !open) } }, enter: nil) { ProjectMenu(model: model, id: p.id) }
    case .version(let p, let v):
      let place = v.version.placeLabel(among: p.versions.map(\.version), full: true) ?? ""
      ManageRow(model: model, id: v.id, name: v.version.name, place: place, detail: progress(v.reviewed, v.screens, v.open + v.inProgress).joined(separator: " \u{00B7} "), when: day(v.lastActivity), exact: moment(v.lastActivity), size: size(v.id),
        face: Tokens.control, lit: lit, indent: 32, current: model.ws?.version.id == v.id, tip: placeLines(p.project.name, v.version), pick: pick, enter: { model.leaveManaging(for: v.id) }) { VersionMenu(model: model, id: v.id) }
    case .removed(let r):
      RemovedRow(model: model, r: r, size: model.usage.map { sized($0.freed[r.id] ?? 0) } ?? "", when: "\(r.deleted ? "Deleted" : "Archived") \(day(r.at, year: false).replacingOccurrences(of: "Today", with: "today").replacingOccurrences(of: "Yesterday", with: "yesterday"))", exact: moment(r.at), lit: lit, pick: pick)
    }
  }
  private func progress(_ done: Int, _ all: Int, _ open: Int) -> [String] { [all == 0 ? "No screens" : "\(done) of \(all) reviewed"] + (open > 0 ? [counted(open, "open note")] : []) }
  private func size(_ id: String) -> String { model.usage.map { sized($0.each[id] ?? 0) } ?? "" }

  private var footer: some View {
    HStack(spacing: 8) {
      if let s = model.status {
        StatusText(s: s)
        if let a = s.action { Button(a) { s.run?(); model.status = nil }.buttonStyle(Quiet()).foregroundStyle(Tokens.accent.color) }
      } else {
        Text(model.usage.map { "Reddle uses \(sized($0.total))" } ?? "Calculating\u{2026}").face(Tokens.label).foregroundStyle(Tokens.subtle.color)
      }
      Spacer()
      if m.tab == .deleted { Button("Delete all for good\u{2026}") { model.askForGood(model.removed) }.buttonStyle(Quiet()).disabled(model.removed.isEmpty || !text.wrappedValue.isEmpty) }
      Button("Done") { model.finishNaming(leaving: true); model.managing = false }.buttonStyle(Primary())
    }
  }

  // MARK: keyboard

  private func move(_ d: Int) {
    let ids = entries(m.tab).map(\.id), i = ids.firstIndex { $0 == m.cursor[m.tab] }
    let j = i.map { $0 + d } ?? (d > 0 ? 0 : ids.count - 1)
    if ids.indices.contains(j) { m.cursor[m.tab] = ids[j] }
  }
  private func fold(_ id: String, _ on: Bool) { withAnimation(Tokens.fast.animation) { if on { m.expanded.insert(id) } else { m.expanded.remove(id) } } }
  /// Left and right belong to the text while there is some.
  private func fold(_ on: Bool) -> KeyPress.Result {
    guard m.tab == .projects, text.wrappedValue.isEmpty, let e = entries(.projects).first(where: { $0.id == m.cursor[.projects] }) else { return .ignored }
    switch e {
    case .project(let p): fold(p.id, on)
    case .version(let p, _): if !on { m.cursor[.projects] = p.id; fold(p.id, false) }
    case .removed: return .ignored
    }
    return .handled
  }
  private func activate(_ e: Entry) {
    switch e {
    case .project(let p): fold(p.id, !m.expanded.contains(p.id))
    case .version(_, let v): model.leaveManaging(for: v.id)
    case .removed: break
    }
  }
}

/// The name while it is typed, with what is wrong with it underneath.
private struct NameField: View {
  let model: AppModel
  var face: Tokens.Face
  @FocusState private var focused: Bool
  var body: some View {
    let m = model.manager
    HStack(spacing: 8) {
      if m.naming?.restoring == true { Text("Restore as").foregroundStyle(Tokens.subtle.color).fixedSize() }
      TextField("Name", text: Binding { m.naming?.text ?? "" } set: { m.naming?.text = $0; m.naming?.error = nil }).textFieldStyle(.plain).face(face).focused($focused)
        .onSubmit { model.finishNaming() }
        .padding(.horizontal, 6).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: Tokens.Radius.small, style: .continuous).fill(Tokens.surface.color))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small, style: .continuous).strokeBorder(Tokens.focus.color, lineWidth: 1.5))
    }
    .onAppear { DispatchQueue.main.async { focused = true } }
    .onChange(of: focused) { was, now in if was, !now { model.finishNaming(leaving: true) } }
  }
}

private struct ManageRow<Items: View>: View {
  let model: AppModel
  var id: String, name: String
  var place = ""
  var detail: String, when: String, exact: String, size: String
  var face: Tokens.Face
  var lit: Bool
  var open: Bool?
  var indent: CGFloat = 0
  var current = false
  var tip: String
  var pick: () -> Void
  var enter: (() -> Void)?
  @ViewBuilder var items: Items
  @State private var hover = false

  var body: some View {
    let naming = model.manager.naming?.ref == id
    HStack(spacing: 8) {
      Group {
        if let open {
          Button(action: pick) { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 32, height: 32).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Tokens.subtle.color).accessibilityHidden(true)
        } else { Color.clear.frame(width: 32, height: 32) }
      }.padding(.trailing, -4)
      VStack(alignment: .leading, spacing: 2) {
        if naming { NameField(model: model, face: face) } else {
          HStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
              Text(name).face(face).layoutPriority(1)
              if !place.isEmpty { Text("\u{00B7}").padding(.horizontal, 6).face(Tokens.label).foregroundStyle(Tokens.subtle.color); Text(place).face(Tokens.label).foregroundStyle(Tokens.subtle.color) }
            }.lineLimit(1).truncationMode(.middle)
            if current { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Tokens.subtle.color).accessibilityHidden(true) }
          }
        }
        if naming, let e = model.manager.naming?.error { Text(e).face(Tokens.label).foregroundStyle(Tokens.accent.color) } else { Text(detail).face(Tokens.label).foregroundStyle(Tokens.subtle.color).lineLimit(1) }
      }.frame(maxWidth: .infinity, alignment: .leading).allowsHitTesting(naming)
      Text(when).face(Tokens.label).foregroundStyle(Tokens.subtle.color).frame(width: 100, alignment: .trailing).allowsHitTesting(false)
      Text(size).face(Tokens.counter).foregroundStyle(Tokens.subtle.color).frame(width: 84, alignment: .trailing).allowsHitTesting(false)
      RowMenu(label: "Actions for \(name)") { items }
    }
    .padding(.leading, 12 + indent - 8).padding(.trailing, 12).frame(height: 60)
    .background(RowButton(lit: lit, hover: hover, tip: "\(tip)\nActive \(exact)", pick: pick, enter: enter))
    .onHover { hover = $0 }
    .contextMenu { items }
    .accessibilityElement(children: naming ? .contain : .combine)
    .accessibilityLabel([name, place, detail, "active \(when)", size, current ? "on show" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
    .accessibilityValue(open.map { $0 ? "expanded" : "collapsed" } ?? "")
    .accessibilityAddTraits(lit ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { if let enter { enter() } else { pick() } }
    .accessibilityActions { items }
  }
}

private struct RemovedRow: View {
  let model: AppModel
  var r: Removed
  var size: String, when: String, exact: String
  var lit: Bool
  var pick: () -> Void
  @State private var hover = false
  var body: some View {
    let naming = model.manager.naming?.ref == r.id, kind = model.kind(of: r)
    let detail = ([kind.prefix(1).uppercased() + kind.dropFirst()] + [model.place(of: r, inRow: true)].filter { !$0.isEmpty } + r.contents.line(r.kind).components(separatedBy: " \u{00B7} ").filter { $0 != "No notes" }).joined(separator: " \u{00B7} ")
    let called = model.removed.contains { $0.id != r.id && $0.name == r.name } ? "\(r.name), \(kind == r.kind.word ? "" : "\(kind), ")\(model.place(of: r))" : r.name
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        if naming { NameField(model: model, face: Tokens.control) } else { Text(r.name).lineLimit(1).truncationMode(.middle) }
        if naming, let e = model.manager.naming?.error { Text(e).face(Tokens.label).foregroundStyle(Tokens.accent.color) } else { Text(detail).face(Tokens.label).foregroundStyle(Tokens.subtle.color).lineLimit(1).truncationMode(.middle) }
      }.frame(maxWidth: .infinity, alignment: .leading).allowsHitTesting(naming)
      Text(when).face(Tokens.label).foregroundStyle(Tokens.subtle.color).frame(width: 112, alignment: .trailing).allowsHitTesting(false)
      Text(size).face(Tokens.counter).foregroundStyle(Tokens.subtle.color).frame(width: 68, alignment: .trailing).allowsHitTesting(false)
      Button { if naming { model.finishNaming() } else { model.putBack(r) } } label: { SymbolLabel(title: naming ? "Restore" : "Put back", symbol: "arrow.uturn.backward") }.buttonStyle(Quiet()).fixedSize().accessibilityLabel("Put back \(called)")
      RowMenu(label: "Actions for \(called)") { items }.padding(.leading, -8)
    }
    .padding(.horizontal, 12).frame(height: 60)
    .background(RowButton(lit: lit, hover: hover, tip: [r.name, r.place, "\(r.deleted ? "Deleted" : "Archived") \(exact)"].filter { !$0.isEmpty }.joined(separator: "\n"), pick: pick))
    .onHover { hover = $0 }
    .contextMenu { Button("Put back") { model.putBack(r) }; Divider(); items }
    .accessibilityElement(children: .contain)
    .accessibilityLabel([r.name, detail, when, size].filter { !$0.isEmpty }.joined(separator: ", "))
    .accessibilityAddTraits(lit ? .isSelected : [])
  }
  private var items: some View { Button("Delete for good\u{2026}") { model.askForGood([r]) } }
}

/// Everything in a row that is not a control of its own. The text in front lets clicks through to it.
private struct RowButton: View {
  var lit: Bool, hover: Bool, tip: String
  var pick: () -> Void
  var enter: (() -> Void)?
  @State private var last = Date.distantPast
  var body: some View {
    Button {
      let now = Date(), twice = now.timeIntervalSince(last) < NSEvent.doubleClickInterval
      last = now
      if twice, let enter { enter() } else { pick() }
    } label: { Rectangle().fill(lit ? Tokens.inset.color : hover ? Tokens.hover.color : .clear).contentShape(Rectangle()) }
      .buttonStyle(.plain).focusable(false).help(tip).accessibilityHidden(true)
  }
}

private struct RowMenu<Items: View>: View {
  var label: String
  @ViewBuilder var items: Items
  var body: some View {
    Menu { items } label: { Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium)) }
      .menuStyle(.button).buttonStyle(Quiet(square: true)).menuIndicator(.hidden).fixedSize().foregroundStyle(Tokens.subtle.color).help("Actions").accessibilityLabel(label)
  }
}
