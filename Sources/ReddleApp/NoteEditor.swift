import AppKit
import ReddleCore
import SwiftUI

/// The text box that sits beside a mark. Saves as you type.
struct NoteEditor: View {
  let model: AppModel
  @State private var height: CGFloat = 20
  var body: some View {
    let n = model.note(model.editingId)
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        if let n {
          Text("#\(n.id.dropFirst())").foregroundStyle(Tokens.accent.color)
          Text(model.target(of: n)).lineLimit(1).truncationMode(.middle).help(model.target(of: n))
          }
        Spacer(minLength: 0)
        Button { model.closeEditor() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .medium)).frame(width: 20, height: 20).contentShape(Rectangle()) }
          .buttonStyle(.plain).foregroundStyle(Tokens.subtle.color).help("Close note (Esc)").accessibilityLabel("Close note")
      }.face(Tokens.label)
      if let n, let scope = model.scope(of: n) { Text(scope).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Tokens.subtle.color).padding(.top, -6) }
      ZStack(alignment: .topLeading) {
        if model.draft.isEmpty { Text("Add a note…").face(Tokens.body).foregroundStyle(Tokens.subtle.color).allowsHitTesting(false) }
        GrowingText(text: Binding(get: { model.draft }, set: { model.draft = $0 }), height: $height, id: model.editingId ?? "") { model.closeEditor() } cancel: { model.closeEditor() }
      }
      .frame(height: min(168, max(36, height)))
      if let n, let last = n.replies.last {
        VStack(alignment: .leading, spacing: 2) {
          Text(last.author == "reviewer" ? "You" : last.author).face(Tokens.caption).foregroundStyle(Tokens.subtle.color)
          Text(last.body).face(Tokens.body).lineLimit(4)
        }.padding(.leading, 9).overlay(alignment: .leading) { Rectangle().fill(Tokens.line.color).frame(width: 2) }
      }
      if model.saveError != nil {
        HStack(spacing: 0) {
          Text("Couldn't save this note").foregroundStyle(Tokens.accent.color)
          Spacer()
          Button("Retry") { model.flush() }.buttonStyle(Quiet())
          Button("Copy text") { NSPasteboard.app.clearContents(); NSPasteboard.app.setString(model.draft, forType: .string) }.buttonStyle(Quiet())
        }.face(Tokens.label)
      }
    }
    .padding(.horizontal, 14).padding(.vertical, 12).frame(width: 256, alignment: .leading)
    .foregroundStyle(Tokens.ink.color)
    .modifier(Floating(radius: Tokens.Radius.dock, fill: Tokens.raised, shadows: Tokens.sheetShadow))
    .onChange(of: height) { model.canvas?.editorResized() }
    .onChange(of: n?.replies.count) { model.canvas?.editorResized() }
    .accessibilityElement(children: .contain).accessibilityLabel("Note editor")
  }
}

/// A plain NSTextView, so dictation, spelling, input methods and undo all behave.
/// Return finishes, Shift-Return adds a line.
struct GrowingText: NSViewRepresentable {
  @Binding var text: String
  @Binding var height: CGFloat
  var id: String
  /// Starts typing as soon as it appears.
  var takesFocus = false
  var done: () -> Void
  var cancel: () -> Void

  final class Field: NSTextView {
    var done: () -> Void = {}, cancel: () -> Void = {}
    var takesFocus = false
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard takesFocus, window != nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.window else { return }
        window.makeFirstResponder(self)
        self.setSelectedRange(NSRange(location: self.string.utf16.count, length: 0))
      }
    }
    override func keyDown(with e: NSEvent) {
      if hasMarkedText() { return super.keyDown(with: e) }
      if e.keyCode == 36 || e.keyCode == 76, !e.modifierFlags.contains(.shift) { return done() }
      super.keyDown(with: e)
    }
    override func cancelOperation(_ sender: Any?) { cancel() }
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: GrowingText
    var id = ""
    /// Typing has its own undo history. AppModel keeps the one for whole notes and marks.
    let typing = UndoManager()
    init(_ p: GrowingText) { parent = p }
    func undoManager(for view: NSTextView) -> UndoManager? { typing }
    /// Puts a note in the box. The box is reused, so this must happen before anyone types.
    func show(_ text: String, id: String, in t: NSTextView) {
      if id == self.id, t.string == text || t.hasMarkedText() { return }
      self.id = id
      if t.string != text { t.string = text }
      typing.removeAllActions()
      measure(t)
    }
    func textDidChange(_ n: Notification) {
      guard let t = n.object as? NSTextView else { return }
      parent.text = t.string
      measure(t)
    }
    func measure(_ t: NSTextView) {
      guard let c = t.textContainer, let m = t.layoutManager else { return }
      m.ensureLayout(for: c)
      let h = ceil(m.usedRect(for: c).height)
      if abs(h - parent.height) > 0.5 { DispatchQueue.main.async { self.parent.height = h } }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let t = Field(usingTextLayoutManager: false)
    t.delegate = context.coordinator
    t.takesFocus = takesFocus
    t.isRichText = false
    t.font = Tokens.body.ns
    t.textColor = Tokens.ink.ns
    t.insertionPointColor = Tokens.accent.ns
    t.drawsBackground = false
    t.textContainerInset = .zero
    t.textContainer?.lineFragmentPadding = 0
    t.textContainer?.widthTracksTextView = true
    t.isVerticallyResizable = true
    t.isHorizontallyResizable = false
    t.autoresizingMask = [.width]
    t.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    t.allowsUndo = true
    t.isContinuousSpellCheckingEnabled = true
    t.setAccessibilityLabel("Note")
    let s = NSScrollView()
    s.documentView = t
    s.drawsBackground = false
    s.hasVerticalScroller = true
    s.autohidesScrollers = true
    s.scrollerStyle = .overlay
    return s
  }
  func updateNSView(_ s: NSScrollView, context: Context) {
    guard let t = s.documentView as? Field else { return }
    context.coordinator.parent = self
    t.done = done
    t.cancel = cancel
    context.coordinator.show(text, id: id, in: t)
  }
}
