import ReddleCore
import ReddleLink
import SwiftUI

/// All notes of the version, and each one with its answers.
struct NotesSheet: View {
  @Bindable var stage: Stage
  @State var scope: Scope?
  @State private var path: [String] = []
  @Environment(\.dynamicTypeSize) private var size
  private var review: Review { stage.review }

  var body: some View {
    NavigationStack(path: $path) {
      let rows = review.ws.map { $0.notes(for: scope == nil ? review.filter : .all).filter { n in scope?.holds(n) ?? true } } ?? []
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if stage.notesFirst { Text("Review remaining notes first").face(Tokens.body).foregroundStyle(Tokens.subtle.color).padding(.top, 8) }
          if let scope {
            HStack {
              Button { withAnimation { self.scope = nil } } label: { Label(name(scope), systemImage: "xmark").labelStyle(Trailing()) }.buttonStyle(.quiet).lineLimit(1).accessibilityLabel("Show all targets")
              Spacer()
              Button("Add note", systemImage: "plus.bubble") { add(scope) }.labelStyle(.iconOnly).buttonStyle(.symbol(44))
            }
          } else { filters }
          if review.fixCount > 0, scope == nil, review.filter == .all || review.filter == .resolved {
            Button { stage.startFixes() } label: {
              HStack {
                Label("Review \(Say.count(review.fixCount, "fix"))", systemImage: "checkmark.circle").face(Tokens.control)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
              }.foregroundStyle(Tokens.pending.color).frame(minHeight: 52).contentShape(.rect)
            }.buttonStyle(.plain)
            Divider().overlay(Tokens.rule.color)
          }
          ForEach(rows) { n in
            NavigationLink(value: n.id) { NoteRow(note: n, ws: review.ws!) }.buttonStyle(.plain)
            Divider().overlay(Tokens.rule.color)
          }
          if rows.isEmpty {
            Empty(title: scope != nil || review.filter == .all ? "No notes" : "No \(review.filter.rawValue.lowercased()) notes", text: nil, action: review.filter == .all && scope == nil && review.screen != nil ? "Add screen note" : nil) {
              stage.sheet = nil
              stage.addScreenNote()
            }.padding(.top, 32)
          }
        }.padding(.horizontal, 20).padding(.bottom, 24)
      }
      .background(Tokens.raised.color)
      .navigationTitle("Notes").toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) { Button("Hand off", systemImage: "square.and.arrow.up") { stage.sheet = .handOff } }
        ToolbarItem(placement: .topBarTrailing) { CloseButton(stage: stage, name: "Notes") }
      }
      .navigationDestination(for: String.self) { NoteDetail(stage: stage, id: $0, pushed: true) }
    }
    .presentationDragIndicator(.visible)
  }

  @ViewBuilder private var filters: some View {
    if size >= .xxxLarge {
      Picker("Filter", selection: Binding { review.filter } set: { review.filter = $0 }) { ForEach(NoteFilter.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.menu).frame(minHeight: 44)
    } else {
      Picker("Filter", selection: Binding { review.filter } set: { review.filter = $0 }) { ForEach(NoteFilter.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).controlSize(.large).padding(.vertical, 8)
    }
  }
  private func name(_ s: Scope) -> String {
    guard let ws = review.ws else { return "" }
    switch s {
    case .flow(let id): return ws.flows.first { $0.id == id }?.name ?? "Flow"
    case .link(let id): return ws.links.first { $0.id == id }.map(ws.ends) ?? "Link"
    case .screen(let id), .node(let id): return ws.screen(id)?.fullTitle ?? "Screen"
    }
  }
  private func add(_ s: Scope) {
    stage.sheet = nil
    switch s {
    case .flow(let id): stage.addNote(flow: id)
    case .link(let id): stage.addNote(link: id)
    case .node(let id): stage.addNote(node: id)
    case .screen(let id): stage.go(to: id); stage.addScreenNote()
    }
  }
}
private struct Trailing: LabelStyle {
  func makeBody(configuration c: Configuration) -> some View { HStack(spacing: 6) { c.title; c.icon.font(.system(size: 12, weight: .semibold)) } }
}

struct StatusTag: View {
  var status: NoteStatus
  var body: some View {
    HStack(spacing: 4) { Image(systemName: status.symbol).font(.system(size: 13, weight: .medium)); Text(status.title) }.face(Tokens.label).foregroundStyle(status.colour).lineLimit(1).fixedSize()
  }
}

struct NoteRow: View {
  var note: Note, ws: Workspace
  @Environment(\.dynamicTypeSize) private var size
  var body: some View {
    let facts = [ws.detail(of: note), note.assignee.isEmpty || !(note.status == .inProgress || note.status == .resolved) ? nil : note.assignee].compactMap { $0 }
    VStack(alignment: .leading, spacing: 0) {
      if size >= .xxxLarge { name; StatusTag(status: note.status).padding(.top, 2) } else { HStack(alignment: .firstTextBaseline) { name; Spacer(minLength: 8); StatusTag(status: note.status) } }
      if !facts.isEmpty { Text(facts.joined(separator: " \u{00B7} ")).face(Tokens.caption).foregroundStyle(Tokens.subtle.color) }
      Text(note.body.isEmpty ? "Marked area" : note.body).face(Tokens.body).foregroundStyle(Tokens.ink.color).lineLimit(size >= .accessibility1 ? nil : 2).padding(.top, 4)
    }
    .padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect).accessibilityElement(children: .combine)
  }
  private var name: some View {
    Text("\(Text(Review.number(note.id)).foregroundStyle(Tokens.accent.color))  \(ws.heading(of: note))").foregroundStyle(Tokens.ink.color).face(Tokens.title).lineLimit(size >= .xxxLarge ? nil : note.target == .link ? 2 : 1).truncationMode(.middle)
  }
}

/// One note with everything that was said about it.
struct NoteDetail: View {
  @Bindable var stage: Stage
  var id: String
  var pushed = false
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.verticalSizeClass) private var height
  @State private var typing = false
  private var review: Review { stage.review }
  /// The keyboard leaves only a strip of a phone on its side. That goes to what the reply is about.
  private var cramped: Bool { typing && height == .compact }

  var body: some View {
    let n = review.note(id)
    ScrollViewReader { scroll in
      ScrollView {
        if let n, cramped {
          VStack(alignment: .leading, spacing: 2) {
            let r = n.replies.last
            Text("\(Text(Review.number(n.id)).foregroundStyle(Tokens.accent.color))  \(r.map { $0.author == "reviewer" ? "You" : $0.author } ?? review.ws?.heading(of: n) ?? "")").face(Tokens.caption).foregroundStyle(Tokens.subtle.color).lineLimit(1)
            Text(r?.body ?? (n.body.isEmpty ? "Marked area" : n.body)).face(Tokens.body).foregroundStyle(Tokens.ink.color).fixedSize(horizontal: false, vertical: true)
          }.padding(.horizontal, 20).padding(.top, 12).padding(.trailing, 44).frame(maxWidth: .infinity, alignment: .leading)
        } else if let n, let ws = review.ws {
          VStack(alignment: .leading, spacing: 12) {
            Button { stage.sheet = nil; if !stage.fixing { stage.reveal(n.id) } } label: {
              HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "viewfinder").font(.system(size: 16)).foregroundStyle(Tokens.subtle.color)
                VStack(alignment: .leading, spacing: 2) {
                  Text(ws.heading(of: n)).face(Tokens.title).foregroundStyle(Tokens.ink.color)
                  let facts = [ws.detail(of: n), n.assignee.isEmpty ? nil : n.assignee, isEarlier(n) ? "Earlier capture" : nil].compactMap { $0 }
                  if !facts.isEmpty { Text(facts.joined(separator: " \u{00B7} ")).face(Tokens.caption).foregroundStyle(Tokens.subtle.color) }
                }
                Spacer(minLength: 8)
                StatusTag(status: n.status)
              }.frame(minHeight: 44).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel("Show \(ws.heading(of: n))").accessibilityValue(n.status.title)
            Text(n.body.isEmpty ? "Marked area" : n.body).face(Tokens.body).foregroundStyle(Tokens.ink.color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !stage.fixing { shortcuts(n) }
            ForEach(n.replies) { r in
              VStack(alignment: .leading, spacing: 2) {
                Text("\(r.author == "reviewer" ? "You" : r.author) \u{00B7} \(Say.when(r.createdAt))").face(Tokens.caption).foregroundStyle(Tokens.subtle.color)
                Text(r.body).face(Tokens.body).foregroundStyle(Tokens.ink.color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
              }
              .padding(.leading, 12).overlay(alignment: .leading) { Rectangle().fill(Tokens.rule.color).frame(width: 2) }.padding(.top, 4).accessibilityElement(children: .combine).id(r.id)
            }
          }.padding(.horizontal, 20).padding(.bottom, 16).frame(maxWidth: .infinity, alignment: .leading)
        } else { Empty(title: "This note is no longer on your Mac", text: nil).padding(20) }
      }
      .onChange(of: n?.replies.last?.id) { a, b in if a != b, let b, n?.replies.last?.author == "reviewer" { withAnimation { scroll.scrollTo(b, anchor: .bottom) } } }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { if n != nil { ReplyBar(stage: stage, id: id) { typing = $0 } } }
    .overlay(alignment: .topTrailing) {
      if cramped {
        Button { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) } label: { Label("Hide keyboard", systemImage: "keyboard.chevron.compact.down") }
          .buttonStyle(.symbol(44)).padding(.trailing, 12)
      }
    }
    .toolbar(cramped ? .hidden : .automatic, for: .navigationBar)
    .background(Tokens.raised.color)
    .navigationTitle("Note \(Review.number(stage.desk.real(id)))").toolbarTitleDisplayMode(.inline)
    .toolbar {
      if let n, !stage.fixing { ToolbarItem(placement: .topBarTrailing) { menu(n) } }
      ToolbarItem(placement: .topBarTrailing) { CloseButton(stage: stage, name: "note") }
    }
    .onAppear { review.selected = stage.desk.real(id) }
  }

  private func isEarlier(_ n: Note) -> Bool { n.captureId != nil && review.ws?.screen(n.screenId)?.latest.map { $0.id != n.captureId } == true }
  private func canMark(_ n: Note) -> Bool { n.target == .screen && n.captureId != nil && !(n.time == nil && review.ws?.scope(of: n) != nil) }

  @ViewBuilder private func shortcuts(_ n: Note) -> some View {
    let row = size >= .accessibility1 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 20))
    row {
      if n.status == .resolved { Button { stage.startFixes(at: n.id) } label: { Label("Review fix", systemImage: "checkmark.circle") } }
      if n.status == .closed { Button { stage.sheet = .reopen(n.id) } label: { Label("Reopen", systemImage: "arrow.uturn.backward") } }
      if n.needsAgent {
        Button { stage.edit(n.id) } label: { Label("Edit note", systemImage: "pencil") }
        if canMark(n) { Button { mark(n) } label: { Label("Add mark", systemImage: "pencil.tip") } }
      }
    }.buttonStyle(.quiet)
  }
  private func mark(_ n: Note) {
    stage.sheet = nil
    stage.reveal(n.id)
    stage.startMarking(note: n.id)
  }
  private func menu(_ n: Note) -> some View {
    Menu {
      Button("Edit note", systemImage: "pencil") { stage.edit(n.id) }
      if canMark(n) {
        Button("Add mark", systemImage: "plus") { mark(n) }
        if !n.marks.isEmpty { Button("Edit marks", systemImage: "square.and.pencil") { stage.sheet = nil; stage.reveal(n.id); stage.hand = .move(note: n.id) } }
      }
      if n.status == .resolved { Button("Review fix", systemImage: "checkmark.circle") { stage.startFixes(at: n.id) } }
      if n.status == .closed { Button("Reopen", systemImage: "arrow.uturn.backward") { stage.sheet = .reopen(n.id) } }
      Divider()
      Button("Undo", systemImage: "arrow.uturn.backward") { stage.undo() }.disabled(!review.canUndo)
      Button("Delete note\u{2026}", systemImage: "trash", role: .destructive) { stage.sheet = nil; stage.deleting = n.id }
    } label: { Label("Note actions", systemImage: "ellipsis") }.menuLook()
  }
}

/// Stays at the bottom, and keeps what was typed until it is sent.
private struct ReplyBar: View {
  let stage: Stage, id: String
  var typing: (Bool) -> Void
  @Environment(\.verticalSizeClass) private var height
  var body: some View {
    let key = stage.desk.real(id), text = Binding { stage.review.replies[key] ?? "" } set: { stage.review.replies[key] = $0.isEmpty ? nil : $0 }
    let empty = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    HStack(alignment: .bottom, spacing: 4) {
      TextBox(text: text, hint: "Add a reply\u{2026}", most: height == .compact ? 68 : 132, name: "Reply", typing: typing).padding(.horizontal, 12).background(Tokens.inset.color, in: .rect(cornerRadius: 14))
      Button { stage.review.reply(key) } label: { Label("Send reply", systemImage: "arrow.up.circle.fill").font(.system(size: 28)) }
        .labelStyle(.iconOnly).foregroundStyle(empty ? Tokens.muted.color : Tokens.accent.color).frame(width: 44, height: 44).contentShape(.rect).buttonStyle(.plain).disabled(empty)
    }
    .padding(.leading, 20).padding(.trailing, 12).padding(.vertical, 8).background(Tokens.raised.color)
  }
}

struct CloseButton: View {
  let stage: Stage, name: String
  var body: some View { Button("Close \(name)", systemImage: "xmark") { stage.sheet = nil }.tint(Tokens.ink.color) }
}
