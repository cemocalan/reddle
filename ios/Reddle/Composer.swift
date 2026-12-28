import ReddleCore
import ReddleLink
import SwiftUI
import UIKit

/// A text box that grows with what is in it. UIKit's own, so undo and the caret work as everywhere.
struct TextBox: UIViewRepresentable {
  @Binding var text: String
  var hint: String
  var least: CGFloat = 44, most: CGFloat = 154
  var focused = false
  /// What VoiceOver calls it.
  var name = "Note"
  var typing: (Bool) -> Void = { _ in }
  /// Gives the owner a hold of the box, for undo.
  var hold: (UITextView) -> Void = { _ in }
  var done: () -> Void = {}

  func makeCoordinator() -> Keeper { Keeper(self) }
  func makeUIView(context: Context) -> Box {
    let v = Box()
    v.delegate = context.coordinator
    v.font = Tokens.body.scaled()
    v.adjustsFontForContentSizeCategory = true
    v.textColor = Tokens.ink.ui
    v.tintColor = Tokens.accent.ui
    v.backgroundColor = nil
    v.textContainerInset = UIEdgeInsets(top: 12, left: 0, bottom: 12, right: 0)
    v.textContainer.lineFragmentPadding = 0
    v.text = text
    v.hint.text = hint
    v.hint.isHidden = !text.isEmpty
    v.accessibilityLabel = name
    v.accessibilityHint = hint
    v.wantsFocus = focused
    v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    hold(v)
    return v
  }
  func updateUIView(_ v: Box, context: Context) {
    context.coordinator.box = self
    if v.text != text, v.markedTextRange == nil { v.text = text }
    v.hint.isHidden = !v.text.isEmpty
  }
  func sizeThatFits(_ p: ProposedViewSize, uiView v: Box, context: Context) -> CGSize? {
    let w = p.width ?? 300, h = v.sizeThatFits(CGSize(width: w, height: .infinity)).height
    v.isScrollEnabled = h > most
    guard h > most, let line = v.font?.lineHeight else { return CGSize(width: w, height: max(h, least)) }
    // Only whole lines, so none is cut in half at the edge.
    let edge = v.textContainerInset.bottom
    return CGSize(width: w, height: ceil(max(1, ((most - edge) / line).rounded(.down)) * line + edge))
  }

  final class Keeper: NSObject, UITextViewDelegate {
    var box: TextBox
    init(_ b: TextBox) { box = b }
    func textViewDidBeginEditing(_ v: UITextView) { box.typing(true) }
    func textViewDidEndEditing(_ v: UITextView) { box.typing(false) }
    func textViewDidChange(_ v: UITextView) {
      box.text = v.text
      (v as? Box)?.hint.isHidden = !v.text.isEmpty
    }
    /// iOS scrolls just far enough to show the caret, which cuts the line at the top in half.
    func scrollViewDidScroll(_ s: UIScrollView) { if !s.isTracking, !s.isDecelerating { (s as? Box)?.settle() } }
    func scrollViewWillEndDragging(_ s: UIScrollView, withVelocity v: CGPoint, targetContentOffset to: UnsafeMutablePointer<CGPoint>) {
      guard let b = s as? Box, let line = b.font?.lineHeight, to.pointee.y > 0, to.pointee.y < b.foot else { return }
      to.pointee.y = min(b.foot, b.textContainerInset.top + ((to.pointee.y - b.textContainerInset.top) / line).rounded() * line)
    }
  }
  final class Box: UITextView {
    let hint = UILabel()
    var wantsFocus = false
    init() {
      super.init(frame: .zero, textContainer: nil)
      hint.font = Tokens.body.scaled()
      hint.adjustsFontForContentSizeCategory = true
      hint.textColor = Tokens.subtle.ui
      hint.isAccessibilityElement = false
      addSubview(hint)
    }
    required init?(coder: NSCoder) { fatalError() }
    private var last = CGSize.zero
    var foot: CGFloat { max(0, contentSize.height - bounds.height) }
    /// With the caret at the end, the foot of the text is what shows.
    func settle() {
      guard isScrollEnabled, isFirstResponder, selectedRange.location + selectedRange.length >= text.utf16.count, abs(contentOffset.y - foot) > 0.5 else { return }
      contentOffset.y = foot
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      // Another size, as after turning the phone: the caret comes back into view.
      if bounds.size != last, isScrollEnabled, isFirstResponder { settle(); scrollRangeToVisible(selectedRange) }
      last = bounds.size
      hint.frame = CGRect(x: 0, y: 12, width: bounds.width, height: hint.intrinsicContentSize.height)
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil, wantsFocus { wantsFocus = false; becomeFirstResponder() }
    }
  }
}

/// Writes one note, with the capture above it.
struct Composer: View {
  let stage: Stage
  @State private var text = ""
  @State private var saving: Task<Void, Never>?
  @State private var box = Held()
  @Environment(\.verticalSizeClass) private var height
  private final class Held { weak var view: UITextView? }

  private var review: Review { stage.review }
  private var note: Note? { review.note(review.writing?.note) }
  private var draft: Change.Draft? { review.writing?.draft }

  var body: some View {
    Group {
      if height == .compact { small } else { tall }
    }
    .background { UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20).fill(Tokens.raised.color).shadow(color: .black.opacity(0.1), radius: 12, y: -2).ignoresSafeArea(edges: .bottom) }
    .onAppear { text = draft?.body ?? "" }
    .onChange(of: text) { save(soon: true) }
    .onChange(of: draft?.body) { _, b in if let b, saving == nil, b != text { text = b } }
    .onDisappear { saving?.cancel() }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in save(soon: false) }
  }

  private var tall: some View {
    VStack(alignment: .leading, spacing: 0) {
      if stage.desk.storageFailed { failed }
      if review.isEarlier, draft?.screenId != nil {
        HStack { Text("Earlier capture").face(Tokens.label).foregroundStyle(Tokens.subtle.color); Spacer(); Button("Show latest") { done(); review.showLatest() }.buttonStyle(.quiet) }.frame(height: 44)
      }
      HStack(spacing: 8) {
        heading
        Spacer(minLength: 8)
        Button("Done", action: done).buttonStyle(.quiet)
      }.frame(minHeight: 48)
      field
      HStack(spacing: 16) {
        // Very large text leaves room for the symbols only.
        ViewThatFits(in: .horizontal) { HStack(spacing: 16) { actions }.fixedSize(); HStack(spacing: 16) { actions }.labelStyle(.iconOnly) }
        Spacer(minLength: 0)
        Button(action: undo) { Label("Undo", systemImage: "arrow.uturn.backward") }.buttonStyle(.symbol(44)).disabled(!canUndo)
        Button(action: redo) { Label("Redo", systemImage: "arrow.uturn.forward") }.buttonStyle(.symbol(44)).disabled(!canRedo)
      }.frame(height: 48)
    }.padding(.horizontal, 16)
  }
  /// One line next to its buttons, for a phone on its side.
  private var small: some View {
    HStack(spacing: 8) {
      Text(number).font(Tokens.title.font).foregroundStyle(Tokens.accent.color)
      TextBox(text: $text, hint: "Add a note\u{2026}", most: 60, focused: true, hold: { box.view = $0 })
      Menu {
        actions
        Button("Undo", systemImage: "arrow.uturn.backward", action: undo).disabled(!canUndo)
        Button("Redo", systemImage: "arrow.uturn.forward", action: redo).disabled(!canRedo)
      } label: { Label("More", systemImage: "ellipsis") }.buttonStyle(.symbol(44))
      Button("Done", action: done).buttonStyle(.quiet)
    }.padding(.horizontal, 16).padding(.vertical, 4)
  }

  private var field: some View { TextBox(text: $text, hint: "Add a note\u{2026}", least: 52, most: 154, focused: true, hold: { box.view = $0 }) }

  private var number: String { review.writing?.note.map { Review.number(stage.desk.real($0)) } ?? "New" }
  private var heading: some View {
    HStack(spacing: 6) {
      if stage.desk.isAway { Image(systemName: "icloud.slash").font(.system(size: 14)).foregroundStyle(Tokens.subtle.color).accessibilityLabel("Offline. Saved on this iPhone") }
      Text(number).foregroundStyle(Tokens.accent.color)
      Text(target).foregroundStyle(Tokens.ink.color).lineLimit(1).truncationMode(.middle)
      if let s = scope { Text(s).face(Tokens.counter).foregroundStyle(Tokens.subtle.color).lineLimit(1) }
    }.face(Tokens.title).accessibilityElement(children: .ignore).accessibilityLabel("Note \(number), \([target, like.flatMap { review.ws?.detail(of: $0) }].compactMap { $0 }.joined(separator: ", "))").accessibilityAddTraits(.isHeader)
  }
  private var like: Note? { note ?? draft?.note(id: "") }
  private var target: String { like.flatMap { review.ws?.heading(of: $0) } ?? "" }
  private var scope: String? { like.flatMap { review.ws?.scope(of: $0) } }

  /// Marks only make sense on a capture that is on show, and not on a whole clip.
  private var canMark: Bool { draft?.target == .screen && stage.shown?.id == draft?.captureId && stage.shown != nil && !(stage.shown?.kind == .video && like?.time == nil) }
  @ViewBuilder private var actions: some View {
    if canMark {
      Button { leave(for: .draw(note: review.writing?.note)) } label: { Label("Add mark", systemImage: "pencil.tip") }.buttonStyle(.quiet).disabled(!stage.canJudge)
      if note?.marks.isEmpty == false { Button { leave(for: .move(note: note!.id)) } label: { Label("Edit marks", systemImage: "square.and.pencil") }.buttonStyle(.quiet) }
    }
  }

  private var failed: some View {
    HStack(spacing: 16) {
      Text("Couldn\u{2019}t save this note").face(Tokens.label).foregroundStyle(Tokens.accent.color)
      Spacer(minLength: 0)
      Button("Retry") { _ = stage.desk.saveAgain() }.buttonStyle(.quiet)
      Button("Copy text") { UIPasteboard.general.string = text }.buttonStyle(.quiet)
    }.frame(minHeight: 44)
  }

  // MARK: what the buttons do

  private func save(soon: Bool) {
    saving?.cancel()
    saving = nil
    guard draft?.body != text else { return }
    guard soon else { return review.type(text) }
    saving = Task {
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }
      saving = nil
      review.type(text)
    }
  }
  private func done() {
    save(soon: false)
    if stage.desk.storageFailed, !stage.desk.saveAgain() { return }
    stage.finishWriting()
  }
  private func leave(for hand: Hand) {
    save(soon: false)
    // A new note without words has no id yet. The mark will make it.
    let note = review.writing?.note, c = review.writing?.draft.captureId
    if case .draw = hand, note == nil { review.finishWriting(); review.pinned = c; stage.hand = .draw(note: nil); return }
    if case .draw = hand { stage.hand = .draw(note: note) } else { stage.hand = hand }
  }
  /// Every letter typed draws this again, which is when the text's own history changes.
  private var canUndo: Bool { box.view?.undoManager?.canUndo == true || review.canUndo }
  private var canRedo: Bool { box.view?.undoManager?.canRedo == true || review.canRedo }
  private func undo() {
    if let u = box.view?.undoManager, u.canUndo { u.undo() } else { save(soon: false); stage.undo() }
  }
  private func redo() {
    if let u = box.view?.undoManager, u.canRedo { u.redo() } else { stage.redo() }
  }
}
