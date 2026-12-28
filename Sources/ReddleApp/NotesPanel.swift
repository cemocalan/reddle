import ReddleCore
import SwiftUI

struct NotesPanel: View {
  @Bindable var model: AppModel
  var body: some View {
    let list = model.notes(for: model.filter)
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Notes").face(Tokens.title)
        Spacer()
        Menu {
          Button("Clear notes on this screen…") { model.startClearing(model.screenId) }.disabled(model.screenId.map { model.clearable($0, everywhere: false).isEmpty } ?? true)
          Button("Clear notes in this project…") { model.startClearing(nil) }.disabled(model.clearable(nil, everywhere: true).isEmpty)
        } label: { Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium)) }
          .menuStyle(.button).buttonStyle(Quiet(square: true)).menuIndicator(.hidden).fixedSize().foregroundStyle(Tokens.subtle.color).help("Note actions").accessibilityLabel("Note actions").padding(.trailing, -6)
        Button { model.setNotes(open: false) } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .medium)) }
          .buttonStyle(Quiet(square: true)).foregroundStyle(Tokens.subtle.color).help("Close notes (⇧⌘N)").accessibilityLabel("Close notes")
      }.padding(.leading, 16).padding(.trailing, 8).padding(.top, 8)
      HStack(spacing: 2) {
        ForEach(NoteFilter.allCases, id: \.self) { f in
          let on = model.filter == f
          Button { model.setFilter(f) } label: {
            Text(f.rawValue).face(Tokens.label).frame(maxWidth: .infinity).frame(height: 28)
              .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Tokens.raised.color : .clear).shadow(color: .black.opacity(on ? 0.08 : 0), radius: 1, y: 0.5))
              .foregroundStyle(on ? Tokens.ink.color : Tokens.subtle.color).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        }
      }
      .padding(2).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tokens.inset.color)).padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
      Rectangle().fill(Tokens.rule.color).frame(height: 1)
      if list.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text(model.filter == .all ? "No notes" : "No \(model.filter.rawValue.lowercased()) notes").face(Tokens.control)
          if model.filter == .all { Text("Click the capture or draw a mark.").face(Tokens.body).foregroundStyle(Tokens.subtle.color) }
          if model.filter == .resolved { Button("Return to review") { model.returnFromFixes() }.buttonStyle(Primary()).padding(.top, 10) }
        }.padding(16)
        Spacer()
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) { ForEach(list) { n in NoteRow(model: model, note: n).id(n.id) } }
          }
          .onChange(of: model.selectedNoteId) { if let id = model.selectedNoteId { withAnimation(Tokens.step.animation) { proxy.scrollTo(id) } } }
          .onAppear { if let id = model.selectedNoteId { proxy.scrollTo(id) } }
        }
      }
    }
    .frame(maxHeight: .infinity).background(Tokens.surface.color)
    .overlay(alignment: .leading) { Rectangle().fill(Tokens.line.color).frame(width: 1) }
  }
}

struct NoteRow: View {
  @Bindable var model: AppModel
  let note: Note
  @State private var height: CGFloat = 18
  @State private var hover = false
  @FocusState private var replying: Bool

  var body: some View {
    let open = model.selectedNoteId == note.id
    let writing = model.editInPanel && model.editingId == note.id
    VStack(alignment: .leading, spacing: 0) {
      // Clicking again brings the mark back into view.
      Button { model.select(note: note.id) } label: { summary(open: open, writing: writing) }.buttonStyle(.plain).allowsHitTesting(!writing)
      if writing || open {
        VStack(alignment: .leading, spacing: 6) {
          if writing { box }
          if open { thread(writing: writing) }
        }.padding(.horizontal, 20).padding(.bottom, 14)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(open ? Tokens.inset.color : hover ? Tokens.hover.color : .clear)
    .overlay(alignment: .leading) { if open { Rectangle().fill(Tokens.accent.color).frame(width: 3) } }
    .overlay(alignment: .bottom) { Rectangle().fill(Tokens.rule.color).frame(height: 1) }
    .onHover { hover = $0 }
    .contextMenu {
      Button("Edit note") { model.select(note: note.id); model.edit(note: note.id) }
      if note.screenId != nil { Button("Add mark") { model.armExtraMark(note.id) } }
      Button("Reply") { model.select(note: note.id); DispatchQueue.main.async { replying = true } }
      Button(model.checked.contains(note.id) ? "Leave out of handoff" : "Include in handoff") {
        if model.checked.remove(note.id) == nil { model.checked.insert(note.id) }
      }
      if note.status == .resolved { Button("Accept fix") { model.accept(note.id) } }
      if note.status == .closed || note.status == .resolved { Button("Reopen") { model.reopen(note.id) } }
      Divider()
      Button("Delete note") { model.removeNote(note.id) }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Note \(note.id.dropFirst()), \(model.target(of: note)), \(note.status.title)")
    .accessibilityAction { model.select(note: note.id) }
  }

  private func summary(open: Bool, writing: Bool) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("#\(note.id.dropFirst())").foregroundStyle(Tokens.accent.color)
        Text(model.target(of: note)).lineLimit(1).truncationMode(.middle).help(model.target(of: note))
        Spacer(minLength: 4)
        if model.checked.contains(note.id) { Image(systemName: "square.and.arrow.up").font(.system(size: 10)).foregroundStyle(Tokens.subtle.color).help("In the next handoff") }
        Text(note.status.title).face(Tokens.caption).foregroundStyle(note.status == .resolved ? Tokens.pending.color : note.status == .closed ? Tokens.good.color : Tokens.subtle.color)
      }.face(Tokens.label)
      if model.scope(of: note) != nil || !note.assignee.isEmpty && note.status == .inProgress {
        HStack(spacing: 8) {
          if let s = model.scope(of: note) { Text(s).monospacedDigit() }
          if note.status == .inProgress, !note.assignee.isEmpty { Text(note.assignee) }
        }.face(Tokens.caption).foregroundStyle(Tokens.subtle.color)
      }
      if !writing {
        Text(note.body.isEmpty ? "Marked area" : note.body).face(Tokens.body).foregroundStyle(note.body.isEmpty ? Tokens.subtle.color : Tokens.ink.color)
          .lineLimit(open ? nil : 2).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
      }
      if !open, let last = note.replies.last {
        Text("\(last.author == "reviewer" ? "You" : last.author): \(last.body)").face(Tokens.body).foregroundStyle(Tokens.subtle.color).lineLimit(1)
      }
    }
    .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, open || writing ? 6 : 14)
    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
  }

  @ViewBuilder private var box: some View {
    ZStack(alignment: .topLeading) {
      if model.draft.isEmpty { Text("Add a note…").face(Tokens.body).foregroundStyle(Tokens.subtle.color).allowsHitTesting(false) }
      GrowingText(text: $model.draft, height: $height, id: note.id, takesFocus: true) { model.closeEditor() } cancel: { model.closeEditor() }
    }
    .frame(height: min(168, max(52, height)) - 16)
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).fill(Tokens.raised.color))
    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).strokeBorder(Tokens.focus.color, lineWidth: 1.5))
    if model.saveError != nil {
      HStack(spacing: 0) {
        Text("Couldn't save this note").foregroundStyle(Tokens.accent.color)
        Spacer()
        Button("Retry") { model.flush() }.buttonStyle(Quiet())
      }.face(Tokens.label)
    }
  }

  @ViewBuilder private func thread(writing: Bool) -> some View {
    ForEach(note.replies) { r in
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(r.author == "reviewer" ? "You" : r.author)
          Text(Date(timeIntervalSince1970: Double(r.createdAt) / 1000), format: .relative(presentation: .named)).foregroundStyle(Tokens.subtle.color)
        }.face(Tokens.caption)
        Text(r.body).face(Tokens.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }.padding(.leading, 12).padding(.vertical, 2).overlay(alignment: .leading) { Rectangle().fill(Tokens.line.color).frame(width: 2) }
    }
    if !writing {
      TextField("Add a reply…", text: Binding(get: { model.replies[note.id] ?? "" }, set: { model.replies[note.id] = $0 }), axis: .vertical).textFieldStyle(.plain).face(Tokens.body).focused($replying).lineLimit(1...6)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).strokeBorder(Tokens.line.color))
        .onKeyPress(keys: [.return], phases: .down) { p in
          if p.modifiers.contains(.shift) { return .ignored }
          if p.modifiers.contains(.command), model.fixNote?.id == note.id { return .ignored }
          model.sendReply(note.id)
          return .handled
        }
        .onKeyPress(.escape) { replying = false; model.canvas?.takeFocus(); return .handled }
        .padding(.top, 4)
    }
  }
}
