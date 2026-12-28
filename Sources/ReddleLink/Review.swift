import Foundation
import Observation
import ReddleCore

/// Where the reviewer is, what can be undone, and the rules for going through screens and fixes.
@MainActor @Observable public final class Review {
  /// How a capture is shown: as a multiple of the size that fits, around a point in fractions of it.
  public struct Camera: Codable, Equatable, Sendable {
    public var scale, x, y: Double
    public init(scale: Double, x: Double, y: Double) { (self.scale, self.x, self.y) = (scale, x, y) }
  }

  /// What comes back when a version is opened again.
  struct Spot: Codable { var screen: String?, older: String?; var map = false; var filter = NoteFilter.all; var time: Double?; var camera, mapCamera: Camera? }

  /// One thing that can be taken back, and done again.
  struct Step: Codable {
    var name: String
    var back: [Change.Act], again: [Change.Act]
    /// A note that was there before or after, to show it again at once.
    var note: Note?
    var screen: String?
    /// The resolved note that was decided on.
    var fix: String?
  }
  struct Past: Codable { var undo: [Step] = [], redo: [Step] = [] }

  public struct Message: Equatable, Identifiable, Sendable {
    public enum Action: String, Sendable { case undo = "Undo", next = "Next unreviewed", fixes = "Review fixes" }
    public let id = UUID()
    public var text: String
    public var action: Action?
  }

  /// A note that is being written. It has no id until there is something in it.
  public struct Writing: Equatable, Sendable {
    public var note: String?
    public var draft: Change.Draft
    /// As it was before. Nil for a new one.
    public var before: Note?
    var verdict: Verdict?
  }

  /// Going through the resolved notes. The list stays as it was at the start.
  public struct Run: Equatable, Sendable {
    public var ids: [String]
    public var at = 0
    public var decided: Set<String> = []
    public var finished = false
  }

  public let desk: Desk
  public private(set) var screenId: String?
  /// An earlier capture that was asked for.
  public private(set) var olderId: String?
  /// Stays on show while something is drawn or written on it, whatever arrives.
  public var pinned: String?
  public var onMap = false { didSet { if onMap != oldValue { remember() } } }
  public var filter = NoteFilter.all { didSet { if filter != oldValue { remember() } } }
  public var selected: String?
  public private(set) var writing: Writing?
  public private(set) var run: Run?
  public private(set) var message: Message?
  public private(set) var canUndo = false
  public private(set) var canRedo = false
  /// Replies that are not sent yet, by note.
  public var replies: [String: String] = [:] { didSet { if replies != oldValue { saveSoon() } } }
  @ObservationIgnored public var time: Double? { didSet { if time != oldValue { saveSoon() } } }
  @ObservationIgnored public var camera: Camera? { didSet { if camera != oldValue { saveSoon() } } }
  @ObservationIgnored public var mapCamera: Camera? { didSet { if mapCamera != oldValue { saveSoon() } } }

  private struct Kept: Codable { var version: String?; var spots: [String: Spot]; var past: [String: Past]; var replies: [String: String] }
  @ObservationIgnored private var kept: Kept
  @ObservationIgnored private let file: URL
  @ObservationIgnored private var order: [String] = []
  @ObservationIgnored private var saving: Task<Void, Never>?
  @ObservationIgnored private var restoring = false

  public init(desk: Desk, home: URL) {
    self.desk = desk
    file = home.appendingPathComponent("review.json")
    kept = Review.load(file)
    replies = kept.replies
    desk.onLeave = { [weak self] in self?.finishWriting(); self?.save() }
    desk.onArrive = { [weak self] in self?.startOver() }
    desk.onChange = { [weak self] in self?.settle() }
    desk.onRenamed = { [weak self] in self?.renamed($0, $1) }
    resume()
  }

  private static func load(_ file: URL) -> Kept {
    (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept(version: nil, spots: [:], past: [:], replies: [:])
  }
  /// Another Mac. Its versions and notes have the same numbers, so nothing from before may stay.
  private func startOver() {
    saving?.cancel()
    saving = nil
    kept = Review.load(file)
    restoring = true
    (screenId, olderId, onMap, filter, time, camera, mapCamera) = (nil, nil, false, .all, nil, nil, nil)
    (writing, run, selected, pinned, message, order) = (nil, nil, nil, nil, nil, [])
    replies = kept.replies
    restoring = false
    count()
    resume()
  }

  // MARK: reading

  public var ws: Workspace? { desk.workspace }
  public var reviewable: [Screen] { ws?.reviewable ?? [] }
  public var screen: Screen? { ws?.screen(screenId) }
  public var index: Int? { reviewable.firstIndex { $0.id == screenId } }
  public func note(_ id: String?) -> Note? { id.flatMap { ws?.note(desk.real($0)) } }
  /// The number an agent knows it by. A note that never reached the Mac has none.
  public static func number(_ id: String) -> String { Change.isNew(id) ? "New" : "#\(id.dropFirst())" }

  /// The capture on show outside of a comparison.
  public var capture: Capture? {
    guard let s = screen else { return nil }
    return s.captures.first { $0.id == pinned } ?? s.captures.first { $0.id == olderId } ?? s.latest
  }
  public var isEarlier: Bool { capture != nil && capture?.id != screen?.latest?.id }
  public var fixCount: Int { ws?.notes.filter { $0.status == .resolved }.count ?? 0 }

  // MARK: opening

  /// Goes to where the reviewer was last, or to the version with the latest activity.
  public func resume() {
    guard ws == nil else { return }
    let all = (desk.library ?? []).flatMap(\.versions)
    if let v = kept.version, desk.isStored(version: v) || all.contains(where: { $0.id == v }) { return open(version: v) }
    if let v = all.max(by: { $0.lastActivity < $1.lastActivity }) { open(version: v.id) }
  }

  public func open(version id: String, screen: String? = nil) {
    if id != ws?.version.id || kept.version != id {
      finishWriting()
      if ws != nil { remember() }
      (run, selected, pinned, message) = (nil, nil, nil, nil)
      let spot = kept.spots[id] ?? Spot()
      restoring = true
      (screenId, olderId, onMap, filter, time, camera, mapCamera) = (spot.screen, spot.older, spot.map, spot.filter, spot.time, spot.camera, spot.mapCamera)
      restoring = false
      order = []
      kept.version = id
      desk.show(version: id)
      count()
      settle()
      saveSoon()
    }
    if let screen { go(to: screen) }
  }

  /// Something came from the Mac or changed here. Whatever is gone gives way to the next one that is still there.
  private func settle() {
    guard let ws else {
      if let l = desk.library, !desk.isShowing || !l.contains(where: { $0.versions.contains { $0.id == kept.version } }) { resume() }
      return
    }
    let now = ws.reviewable.map(\.id)
    if screenId == nil || !now.contains(screenId!) {
      let i = screenId.flatMap { order.firstIndex(of: $0) }
      let after = i.map { order[($0 + 1)...].first(where: now.contains) } ?? nil, before = i.map { order[..<$0].last(where: now.contains) } ?? nil
      let fresh = ws.reviewable.first { $0.verdict == .unreviewed }?.id ?? now.first
      if writing == nil { show(after ?? before ?? fresh, older: nil) }
      if now.isEmpty, !ws.screens.isEmpty { onMap = true }
    }
    if let o = olderId, screen?.captures.contains(where: { $0.id == o }) != true { olderId = nil }
    if let s = selected, note(s) == nil { selected = nil }
    if !now.isEmpty { order = now }
  }

  private func renamed(_ from: String, _ to: String) {
    if selected == from { selected = to }
    if writing?.note == from { writing?.note = to }
    if let r = replies.removeValue(forKey: from) { replies[to] = r }
  }

  // MARK: moving around

  private func show(_ id: String?, older: String?) {
    if screenId != id { (time, camera, pinned) = (nil, nil, nil) } else if olderId != older { camera = nil }
    (screenId, olderId) = (id, older)
    remember()
  }
  public func go(to id: String, older: String? = nil) {
    guard let s = ws?.screen(id), s.kind == .screen else { return }
    finishWriting()
    show(id, older: s.captures.contains { $0.id == older } && older != s.latest?.id ? older : nil)
  }
  public func neighbour(_ by: Int) -> Screen? { index.flatMap { i in reviewable.indices.contains(i + by) ? reviewable[i + by] : nil } }
  public func step(_ by: Int) { if let s = neighbour(by) { go(to: s.id) } }
  public func showLatest() { pinned = nil; show(screenId, older: nil) }

  /// The next one without a verdict, starting over at the end.
  public var nextUnreviewed: Screen? {
    let all = reviewable, i = index ?? -1
    return (all.suffix(from: min(all.count, i + 1)) + all.prefix(max(0, i))).first { $0.verdict == .unreviewed }
  }
  public func goToNextUnreviewed() { if let s = nextUnreviewed { onMap = false; go(to: s.id) } }

  // MARK: verdicts

  public enum Judged { case done, notesFirst(String), changed }

  /// `seen` is the capture that was on show when the reviewer decided.
  public func judge(_ v: Verdict, seen: String?) -> Judged {
    guard let s = screen, s.verdict != v else { return .done }
    if v == .good {
      guard seen == s.latest?.id else {
        say("Capture changed. Review again.")
        showLatest()
        return .changed
      }
      if let first = ws.map({ $0.ordered($0.notes(on: s.id).filter { $0.status != .closed && !$0.isEmpty }) })?.first {
        say("Review remaining notes first")
        return .notesFirst(first.id)
      }
    }
    let left = reviewable.contains { $0.verdict == .unreviewed }
    perform("Verdict", [.verdict(screen: s.id, verdict: v, capture: seen)], back: [.verdict(screen: s.id, verdict: s.verdict, capture: nil)])
    let name = v == .good ? "Looks good" : v == .needsWork ? "Marked as needs work" : "Marked as not reviewed"
    guard v == .good else { say(name, .undo); return .done }
    if left, !reviewable.contains(where: { $0.verdict == .unreviewed }) {
      say("Review complete", .undo)
    } else if neighbour(1) != nil {
      step(1)
      say(name, .undo)
    } else if nextUnreviewed != nil {
      say("End of the list", .next)
    } else {
      say("Review complete", .undo)
    }
    return .done
  }

  // MARK: writing

  /// Opens the text box for a new note about `draft`. With a mark in it the note is kept from the start.
  public func write(_ draft: Change.Draft) {
    finishWriting()
    writing = Writing(note: nil, draft: draft, before: nil, verdict: ws?.screen(draft.screenId)?.verdict)
    pinned = draft.captureId
    if !draft.marks.isEmpty { begin(draft) }
  }
  public func write(note id: String) {
    guard let n = note(id) else { return }
    if let w = writing, w.note.map(desk.real) == n.id { return }
    finishWriting()
    writing = Writing(
      note: n.id,
      draft: Change.Draft(versionId: n.versionId, target: n.target, screenId: n.screenId, flowId: n.flowId, linkId: n.linkId, captureId: n.captureId, body: n.body, marks: n.marks, time: n.time, until: n.until, markedAt: n.markedAt),
      before: n, verdict: ws?.screen(n.screenId)?.verdict)
    selected = n.id
    if n.screenId == screenId { pinned = n.captureId }
  }

  private func begin(_ d: Change.Draft) {
    let id = Change.newId(), was = ws?.screen(d.screenId)?.verdict
    let on = d.screenId.flatMap { ws?.screen($0) }?.kind == .screen
    writing?.note = id
    selected = id
    let act = Change.Act.add(note: d)
    desk.perform(act, id: id)
    push(Step(name: "Add Note", back: [.remove(note: id, verdict: on ? was : nil)], again: [.restore(note: id, verdict: on ? .needsWork : nil)], note: note(id), screen: d.screenId))
  }

  /// The words so far. Called while typing, a moment after each key.
  public func type(_ text: String) {
    guard var w = writing, w.draft.body != text else { return }
    let was = w.draft.body
    w.draft.body = text
    writing = w
    if let id = w.note { desk.perform(.text(note: id, body: text, was: was)) } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { begin(w.draft) }
  }

  /// Nothing is left of a note that was there before. Closing asks whether it should go.
  public var isEmptied: Bool { writing.map { w in w.before != nil && w.draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (note(w.note)?.marks.isEmpty ?? true) } ?? false }

  public func finishWriting() {
    guard let w = writing else { return }
    writing = nil
    pinned = nil
    guard let id = w.note, let n = note(id) else { return }
    if n.isEmpty, w.before == nil {
      // It never had anything in it that stayed.
      desk.perform(.remove(note: id, verdict: n.screenId == nil ? nil : w.verdict), note: n)
      edit { p in for k in [\Past.undo, \Past.redo] { p[keyPath: k].removeAll { s in (s.back + s.again).contains { self.isAbout($0, id) } } } }
    } else if let b = w.before, b.body != w.draft.body {
      // Only the words written here. The note may also hold what came in from elsewhere.
      push(Step(name: "Edit Note", back: [.text(note: id, body: b.body, was: w.draft.body)], again: [.text(note: id, body: w.draft.body, was: b.body)], screen: n.screenId))
    }
  }
  /// Puts the words back as they were before this note was opened.
  public func revertText() { if let b = writing?.before { type(b.body) } }

  public func set(marks: [Mark], on id: String, markedAt: Double? = nil, name: String) {
    guard let n = note(id), n.marks != marks else { return }
    let t = marks.isEmpty ? nil : markedAt ?? n.markedAt
    perform(name, [.marks(note: n.id, marks: marks, markedAt: t)], back: [.marks(note: n.id, marks: n.marks, markedAt: n.markedAt)])
    writing?.draft.marks = marks
  }
  public func set(from: Double, to: Double?, on id: String) {
    guard let n = note(id), let t = n.time, t != from || n.until != to else { return }
    perform("Change Range", [.span(note: n.id, from: from, to: to)], back: [.span(note: n.id, from: t, to: n.until)])
    writing?.draft.time = from
    writing?.draft.until = to
  }

  public func delete(note id: String) {
    guard let n = note(id) else { return }
    if writing?.note == id { writing = nil; pinned = nil }
    let v = n.screenId.flatMap { ws?.screen($0) }?.verdict
    perform("Delete Note", [.remove(note: n.id, verdict: nil)], back: [.restore(note: n.id, verdict: v)], note: n)
    if selected == n.id { selected = nil }
    say("Note deleted", .undo)
  }
  public func reply(_ id: String) {
    let t = replies[id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, let n = note(id) else { return }
    desk.perform(.reply(note: n.id, body: t))
    replies[id] = nil
  }

  // MARK: fixes

  public func startRun(at id: String? = nil) {
    finishWriting()
    let ids = ws?.notes(for: .resolved).map(\.id) ?? []
    guard !ids.isEmpty else { return }
    run = Run(ids: ids, at: id.flatMap { ids.firstIndex(of: desk.real($0)) } ?? 0)
  }
  public func endRun() { run = nil }
  /// The note to decide on. It stays on show after it stopped being resolved, but cannot be decided then.
  public var fix: Note? { run.flatMap { r in r.finished || !r.ids.indices.contains(r.at) ? nil : note(r.ids[r.at]) } }
  public var canDecide: Bool { fix?.status == .resolved }
  public func canStep(run by: Int) -> Bool { run.map { $0.ids.indices.contains($0.at + by) } ?? false }
  public func step(run by: Int) { if canStep(run: by) { run!.at += by } }

  public func accept(_ id: String) {
    guard let n = note(id), n.status == .resolved else { return }
    decide(n, "Accept Fix", .accept(note: n.id, fix: n.fixCaptureId, reply: ""), .accept(note: n.id, fix: n.fixCaptureId, reply: ""), "Fix accepted")
  }
  public func reopen(_ id: String, reply: String) {
    guard let n = note(id), !n.needsAgent else { return }
    decide(n, "Reopen Note", .reopen(note: n.id, reply: reply.trimmingCharacters(in: .whitespacesAndNewlines)), .status(note: n.id, status: .open, assignee: ""), "Note reopened")
  }
  private func decide(_ n: Note, _ name: String, _ act: Change.Act, _ again: Change.Act, _ said: String) {
    let inRun = run?.ids.contains(n.id) == true
    desk.perform(act)
    push(Step(name: name, back: [.status(note: n.id, status: n.status, assignee: n.assignee)], again: [again], screen: n.screenId, fix: inRun ? n.id : nil))
    if inRun, var r = run {
      r.decided.insert(n.id)
      func open(_ i: Int) -> Bool { !r.decided.contains(r.ids[i]) && note(r.ids[i])?.status == .resolved }
      if let next = r.ids.indices.dropFirst(r.at + 1).first(where: open) ?? r.ids.indices.prefix(r.at).first(where: open) { r.at = next } else { r.finished = true }
      run = r
    }
    say(said, .undo)
  }

  // MARK: undo

  private var past: Past { ws.flatMap { kept.past[$0.version.id] } ?? Past() }
  private func edit(_ body: (inout Past) -> Void) {
    guard let v = ws?.version.id else { return }
    var p = past
    body(&p)
    p.undo = p.undo.suffix(100)
    kept.past[v] = p
    count()
    saveSoon()
  }
  private func count() { let p = past; (canUndo, canRedo) = (!p.undo.isEmpty, !p.redo.isEmpty) }
  private func push(_ s: Step) { edit { $0.undo.append(s); $0.redo = [] } }

  private func perform(_ name: String, _ acts: [Change.Act], back: [Change.Act], note: Note? = nil) {
    for a in acts { desk.perform(a, note: note) }
    push(Step(name: name, back: back, again: acts, note: note, screen: screenId))
  }

  public func undo() { turn(back: true) }
  public func redo() { turn(back: false) }
  private func isAbout(_ a: Change.Act, _ id: String) -> Bool { a.note.map(desk.real) == desk.real(id) }
  private func turn(back: Bool) {
    // A note that is being written stays open while its own marks come and go.
    let next = (back ? past.undo.last : past.redo.last).map { back ? $0.back : $0.again } ?? [], w = writing, n = note(w?.note)
    let mine = n != nil && !next.isEmpty && next.allSatisfy { isAbout($0, n!.id) } && (w?.before == nil || w?.before?.body == w?.draft.body)
    if !mine { finishWriting() } else if next.contains(where: { if case .remove = $0 { true } else { false } }) { (writing, pinned) = (nil, nil) }
    guard var s = back ? past.undo.last : past.redo.last else { return }
    let acts = back ? s.back : s.again
    for a in acts {
      // Keep what goes, so it can come back.
      if case .remove(let id, _) = a, let n = note(id) { s.note = n }
      desk.perform(a, note: s.note)
    }
    edit {
      if back { $0.undo.removeLast(); $0.redo.append(s) } else { $0.redo.removeLast(); $0.undo.append(s) }
    }
    if mine, var w = writing, let n = note(w.note) {
      (w.draft.body, w.draft.marks, w.draft.time, w.draft.until) = (n.body, n.marks, n.time, n.until)
      if w.before != nil { w.before = n }
      writing = w
    }
    if let id = s.fix, var r = run, let i = r.ids.firstIndex(of: desk.real(id)) {
      if back { r.decided.remove(r.ids[i]) } else { r.decided.insert(r.ids[i]) }
      (r.at, r.finished) = (i, false)
      run = r
    } else if let id = s.screen, id != screenId, reviewable.contains(where: { $0.id == id }) {
      show(id, older: nil)
    }
    say(back ? "Undone" : "Done again")
  }

  // MARK: messages

  public func say(_ text: String, _ action: Message.Action? = nil) { message = Message(text: text, action: action) }
  public func hush(_ id: UUID? = nil) { if id == nil || message?.id == id { message = nil } }

  // MARK: remembering

  private func remember() {
    guard !restoring, let v = kept.version else { return }
    kept.spots[v] = Spot(screen: screenId, older: olderId, map: onMap, filter: filter, time: time, camera: camera, mapCamera: mapCamera)
    saveSoon()
  }
  private func saveSoon() {
    guard saving == nil else { return }
    saving = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(400))
      self?.save()
    }
  }
  /// Call before the app may go away.
  public func save() {
    saving?.cancel()
    saving = nil
    if let v = kept.version { kept.spots[v] = Spot(screen: screenId, older: olderId, map: onMap, filter: filter, time: time, camera: camera, mapCamera: mapCamera) }
    kept.replies = replies
    if let d = try? JSONEncoder().encode(kept) { try? d.write(to: file, options: .atomic) }
  }
}
