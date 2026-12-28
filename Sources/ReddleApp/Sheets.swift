import AppKit
import ReddleCore
import SwiftUI

struct HandoffSheet: View {
  let model: AppModel
  init(model: AppModel) {
    self.model = model
    let all = model.ws?.notes ?? [], sent = all.contains { $0.handedOffAt != nil }
    _checked = State(initialValue: model.checked)
    _scope = State(initialValue: !model.checked.isEmpty ? .chosen : sent && all.contains(where: \.isChanged) ? .changed : .open)
  }
  enum Scope: String, CaseIterable { case open = "All open notes", changed = "Changed since last handoff", chosen = "Selected notes" }
  @State private var scope: Scope
  @State private var checked: Set<String>
  @State private var query = ""
  @State private var busy = false
  @State private var done: String?
  @State private var savedFile: URL?
  @State private var failed: String?
  @Environment(\.dismiss) private var dismiss

  private var all: [Note] { model.ordered((model.ws?.notes ?? []).filter { !$0.isEmpty }) }
  private var picked: [Note] {
    switch scope {
    case .open: all.filter(\.needsAgent)
    case .changed: all.filter(\.isChanged)
    case .chosen: all.filter { checked.contains($0.id) }
    }
  }

  var body: some View {
    let notes = picked
    VStack(alignment: .leading, spacing: 0) {
      Text("Hand off notes").face(Tokens.heading)
      Text("\(model.ws?.project.name ?? "") \(model.ws?.version.name ?? "")").foregroundStyle(Tokens.subtle.color).padding(.top, 2)
      SwiftUI.Picker("Notes", selection: $scope) { ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
        .pickerStyle(.radioGroup).labelsHidden().padding(.top, 18)
      if scope == .chosen { list.padding(.top, 12) }
      HStack(spacing: 8) {
        Group {
          if busy { ProgressView().controlSize(.small); Text("Preparing notes…") } else if let failed { Text(failed).lineLimit(2) } else if let done {
            Text(done)
            if let f = savedFile { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) }.buttonStyle(Quiet()) }
          } else { Text(notes.isEmpty ? none : scope == .chosen ? "\(notes.count) selected" : "\(notes.count) \(notes.count == 1 ? "note" : "notes")") }
        }.face(Tokens.label).foregroundStyle(failed != nil ? Tokens.accent.color : Tokens.subtle.color)
        Spacer(minLength: 0)
        Button("Cancel") { dismiss() }.buttonStyle(Quiet()).fixedSize().keyboardShortcut(.cancelAction)
        Button("Export file…") { export() }.buttonStyle(Quiet()).fixedSize().disabled(notes.isEmpty || busy)
        Button("Copy prompt") { copy() }.buttonStyle(Primary()).fixedSize().keyboardShortcut(.defaultAction).disabled(notes.isEmpty || busy)
      }.padding(.top, 22)
    }
    .padding(24).frame(width: 460).background(Tokens.surface.color).foregroundStyle(Tokens.ink.color).face(Tokens.control).tint(Tokens.accent.color)
    .onDisappear { model.canvas?.takeFocus() }
  }

  private var none: String { switch scope { case .open: "No open notes"; case .changed: "No changes since last handoff"; case .chosen: "Choose notes" } }

  @ViewBuilder private var list: some View {
    let rows = all.filter { n in query.isEmpty || "\(n.id) \(model.target(of: n)) \(n.body)".localizedCaseInsensitiveContains(query) }
    VStack(spacing: 0) {
      if all.count > 10 { TextField("Find a note", text: $query).textFieldStyle(.roundedBorder).padding(.bottom, 8) }
      ScrollView {
        LazyVStack(spacing: 0) {
          if rows.isEmpty { Text("No matching notes").face(Tokens.body).foregroundStyle(Tokens.subtle.color).frame(height: 46) }
          ForEach(rows) { n in
            Toggle(isOn: Binding(get: { checked.contains(n.id) }, set: { on in if on { checked.insert(n.id) } else { checked.remove(n.id) }; model.checked = checked })) {
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("#\(n.id.dropFirst())").face(Tokens.counter).foregroundStyle(Tokens.accent.color)
                VStack(alignment: .leading, spacing: 1) {
                  Text(n.body.isEmpty ? "Marked area" : n.body.components(separatedBy: "\n")[0]).lineLimit(1)
                  Text(model.target(of: n)).face(Tokens.caption).foregroundStyle(Tokens.subtle.color).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(n.status.title).face(Tokens.caption).foregroundStyle(Tokens.subtle.color)
              }.contentShape(Rectangle())
            }.toggleStyle(.checkbox).padding(.vertical, 7).padding(.horizontal, 10)
            Rectangle().fill(Tokens.rule.color).frame(height: 1)
          }
        }
      }
      .frame(height: min(240, CGFloat(all.count) * 46 + 2))  // stays put while you search
      .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).fill(Tokens.raised.color))
      .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).strokeBorder(Tokens.line.color))
    }
  }

  /// Runs on its own connection, because drawing marks and reading text takes a moment.
  /// Works out the notes now. The Return shortcut can hold on to an older view of this sheet.
  private func prepare(then: @escaping @MainActor (HandoffResult) throws -> Void) {
    guard let v = model.ws?.version.id, let home = model.store?.home else { return }
    let ids = picked.map(\.id), name = scope == .open ? "open" : scope == .changed ? "changed" : "chosen"
    busy = true
    failed = nil
    done = nil
    Task {
      let r = await Task.detached { () -> Result<HandoffResult, Error> in Result { try Store(home: home).createHandoff(versionId: v, noteIds: ids, scope: name) } }.value
      busy = false
      do {
        try then(r.get())
        model.checked.subtract(ids)
        model.refresh()
      } catch { failed = error.localizedDescription }
    }
  }

  private func copy() {
    prepare { r in
      NSPasteboard.app.clearContents()
      guard NSPasteboard.app.setString(r.prompt, forType: .string) else { throw ReddleError("Couldn't copy the prompt") }
      dismiss()
      model.status = Status(text: "Prompt copied")
    }
  }

  private func export() {
    let p = NSSavePanel()
    p.nameFieldStringValue = "\(slugify(model.ws?.project.name ?? "reddle"))-\(slugify(model.ws?.version.name ?? ""))-review.md"
    p.canCreateDirectories = true
    guard p.runModal() == .OK, let url = p.url else { return }
    prepare { r in
      try r.markdown.write(to: url, atomically: true, encoding: .utf8)
      savedFile = url
      done = "File exported"
    }
  }
}

/// Asks before clearing, and says exactly what goes.
struct ClearSheet: View {
  let model: AppModel
  var screen: String?
  @State private var everywhere = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let notes = model.clearable(screen, everywhere: everywhere), busy = notes.filter { $0.status == .inProgress }.count
    let versions = model.library.first { $0.id == model.ws?.project.id }?.versions.count ?? 1
    VStack(alignment: .leading, spacing: 0) {
      Text(screen == nil ? "Clear notes in \(model.ws?.project.name ?? "this project")?" : "Clear \(count(notes)) on \u{201C}\(model.ws?.screens.first { $0.id == screen }?.fullTitle ?? "this screen")\u{201D}?").face(Tokens.heading).fixedSize(horizontal: false, vertical: true)
      if screen == nil, versions > 1 {
        SwiftUI.Picker("Notes to clear", selection: $everywhere) {
          Text("This version \u{00B7} \(model.ws?.version.name ?? "") \u{00B7} \(count(model.clearable(nil, everywhere: false)))").tag(false)
          Text("All \(versions) versions \u{00B7} \(count(model.clearable(nil, everywhere: true)))").tag(true)
        }.pickerStyle(.radioGroup).labelsHidden().padding(.top, 12)
      }
      Group {
        Text(screen == nil ? "Includes screen, flow, link and version notes." : "This includes all captures of this screen\(model.notesOpen && model.filter != .all ? " and notes hidden by your current filter" : "").")
        if busy > 0 { Text("\(busy) \(busy == 1 ? "note is" : "notes are") in progress with an agent.").foregroundStyle(Tokens.pending.color) }
      }.face(Tokens.body).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("Cancel") { dismiss() }.buttonStyle(Quiet()).keyboardShortcut(.defaultAction)
        // Without the destructive role: macOS then ignores the click in a window that is not in front.
        Button("Clear \(count(notes))") { clear(notes.map(\.id)) }.buttonStyle(Destructive()).disabled(notes.isEmpty)
      }.padding(.top, 20)
    }
    .background(Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true))
    .padding(24).frame(width: 420).background(Tokens.surface.color).foregroundStyle(Tokens.ink.color).face(Tokens.control).tint(Tokens.accent.color)
    .onDisappear { model.canvas?.takeFocus() }
  }
  private func count(_ n: [Note]) -> String { "\(n.count) \(n.count == 1 ? "note" : "notes")" }

  /// Only what the button said. If notes came or went just now, it shows the new count and waits for another click.
  private func clear(_ ids: [String]) {
    guard model.clearable(screen, everywhere: everywhere).map(\.id) == ids else { return model.refresh() }
    dismiss()
    model.clear(ids)
  }
}

struct Destructive: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.foregroundStyle(Tokens.surface.color).padding(.horizontal, 14).frame(minHeight: 32)
      .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).fill(Tokens.accent.color.opacity(configuration.isPressed ? 0.8 : 1)))
      .contentShape(Rectangle()).opacity(enabled ? 1 : 0.35)
  }
}

struct HelpSheet: View {
  @Environment(\.dismiss) private var dismiss
  private let groups: [(String, [(String, String)])] = [
    ("Review", [("Previous or next screen", "← →"), ("Next unreviewed", "⇧ →"), ("Looks good, then next", "G"), ("Compare before and after", "C"), ("Screen or map", "M"), ("Choose a screen", "⌘ J"), ("Switch project", "⌘ O")]),
    ("Mark", [("Select", "V"), ("Pin", "P"), ("Rectangle", "R"), ("Ellipse", "O"), ("Arrow", "A"), ("Draw", "D"), ("Screen note", "N"), ("Hide or show marks", "H"), ("Finish a note", "↩"), ("New line in a note", "⇧ ↩")]),
    ("Notes", [("Show or hide notes", "⇧ ⌘ N"), ("Accept fix", "⌘ ↩"), ("Reopen", "⇧ ⌘ R"), ("Hand off", "⇧ ⌘ E")]),
    ("View", [("Pan", "Space drag"), ("Zoom", "⌘ scroll or pinch"), ("Fit", "⌘ 0"), ("Actual size", "⌘ 1"), ("Fit width", "⇧ ⌘ 0"), ("Scroll a long page", "Page Up, Page Down")]),
    ("Video", [("Play or pause", "Space"), ("Previous or next frame", ", ."), ("Pick a range", "Shift drag, or [ ]"), ("Loop", "L"), ("Note on the whole clip", "⇧ N")]),
  ]
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Keyboard shortcuts").face(Tokens.heading).padding(.bottom, 12)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(groups, id: \.0) { g in
            Text(g.0).face(Tokens.label).foregroundStyle(Tokens.subtle.color).padding(.top, 14).padding(.bottom, 4)
            ForEach(g.1, id: \.0) { row in
              HStack { Text(row.0); Spacer(); Text(row.1).foregroundStyle(Tokens.subtle.color) }.face(Tokens.body).frame(height: 26)
            }
          }
        }.padding(.trailing, 8)
      }.frame(maxHeight: 460)
      HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(Primary()).keyboardShortcut(.defaultAction) }.padding(.top, 16)
    }
    .background(Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true))
    .padding(24).frame(width: 440).background(Tokens.surface.color).foregroundStyle(Tokens.ink.color).face(Tokens.control)
  }
}
