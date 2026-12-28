import AppKit
import Observation
import ReddleCore
import SwiftUI

typealias Project = ReddleCore.Project

enum Mode: String { case screen, map }

enum Tool: String, CaseIterable {
  case select, pin, box, ellipse, arrow, pen
  var title: String {
    switch self {
    case .select: "Select"
    case .pin: "Pin"
    case .box: "Rectangle"
    case .ellipse: "Ellipse"
    case .arrow: "Arrow"
    case .pen: "Draw"
    }
  }
  /// What you get when you use it.
  var detail: String {
    switch self {
    case .select: "Move a mark or drag to pan."
    case .pin: "Click a spot to leave a note."
    case .box: "Drag a box around an area."
    case .ellipse: "Circle something to review."
    case .arrow: "Drag towards what needs changing."
    case .pen: "Draw freely, then add a note."
    }
  }
  var symbol: String {
    switch self {
    case .select: "cursorarrow"
    case .pin: "mappin"
    case .box: "rectangle"
    case .ellipse: "oval"
    case .arrow: "arrow.up.right"
    case .pen: "pencil"
    }
  }
  var key: String {
    switch self { case .select: "v"; case .pin: "p"; case .box: "r"; case .ellipse: "o"; case .arrow: "a"; case .pen: "d" }
  }
}

struct Status: Equatable {
  var text: String { before + name + after }
  /// The name in it gives way when there is no room, the rest stays readable.
  var before: String, name: String, after: String
  var action: String?
  init(text: String, name: String = "", after: String = "", action: String? = nil, run: (@MainActor () -> Void)? = nil) { (before, self.name, self.after, self.action, self.run) = (text, name, after, action, run) }
  static func == (a: Status, b: Status) -> Bool { a.text == b.text && a.action == b.action }
  var run: (@MainActor () -> Void)?
}

@MainActor @Observable final class AppModel {
  // Data
  @ObservationIgnored private(set) var store: Store?
  private(set) var failure: String?
  private(set) var library: [ProjectSummary] = []
  private(set) var ws: Workspace?

  // Where the reviewer is
  private(set) var mode: Mode = .screen
  private(set) var screenId: String?
  var tool: Tool = .pin { didSet { canvas?.toolChanged() } }
  /// The captures on show are drawn. Until then there is nothing to judge, so fixes cannot be accepted or sent back.
  var panesReady = false
  var canDecide: Bool { fixNote != nil && panesReady }
  var marksHidden = false { didSet { canvas?.layoutScene() } }
  private(set) var comparing = false
  /// Set while looking at an older capture because a note was drawn on it.
  private(set) var olderCaptureId: String?

  // Notes
  private(set) var notesOpen = false
  private(set) var filter: NoteFilter = .all
  private(set) var selectedNoteId: String?
  private(set) var editingId: String?
  var draft = "" { didSet { if draft != oldValue, !loadingDraft { scheduleSave() } } }
  private(set) var saveError: String?
  /// The text box sits in the notes panel, because there is no room for it beside the capture.
  var editInPanel = false
  /// Replies being written, by note, so a decision can send them along.
  var replies: [String: String] = [:]
  /// The next mark joins this note instead of starting a new one.
  private(set) var addingMarkTo: String?
  var checked: Set<String> = []

  // Transient
  var status: Status? { didSet { if status != oldValue { fadeStatus() } } }
  var switcherOpen = false
  var screenListOpen = false
  var handoffOpen = false
  var phoneOpen = false
  var helpOpen = false
  /// What the reviewer is about to clear: one screen, or the project.
  struct Clearing: Identifiable { var screen: String?; var id: String { screen ?? "project" } }
  var clearing: Clearing?
  /// Something the reviewer is about to delete, asked over the canvas. Manage projects asks inside its own sheet.
  var asking: Question?
  var managing = false { didSet { if oldValue, !managing { manager.naming = nil; manager.question = nil } } }
  let manager = Manager()
  /// Deleted and archived things, for the list and for the empty window.
  private(set) var removed: [Removed] = []
  private(set) var usage: Store.Usage?
  private(set) var erasing = false
  @ObservationIgnored private var measuring: Task<Void, Never>?
  /// What Undo could still put back.
  @ObservationIgnored private var undoable: Set<String> = []
  let tips = ToolTips()
  /// The note whose stretch is picked on the timeline, so moving its ends changes the note.
  private(set) var rangeNoteId: String?
  var zoomText = "100%"

  @ObservationIgnored weak var canvas: CanvasView?
  @ObservationIgnored weak var window: NSWindow?
  let playback = Playback()
  @ObservationIgnored private var loadingDraft = false
  /// What the text box said when it was last the same as what is stored.
  @ObservationIgnored private var draftStart = ""
  @ObservationIgnored private var saveTask: Task<Void, Never>?
  @ObservationIgnored private var statusTask: Task<Void, Never>?
  @ObservationIgnored private var seenData: Int64 = 0
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var warming: Set<String> = []
  /// Where the reviewer was before going through fixes.
  @ObservationIgnored private var beforeFixes: (screen: String?, mode: Mode)?

  /// Whole notes, marks and verdicts, one step each. Text boxes keep their own history.
  @ObservationIgnored let undo: UndoManager = {
    let u = UndoManager()
    u.groupsByEvent = false
    return u
  }()
  private func onUndo(_ name: String, _ run: @escaping @MainActor (AppModel) -> Void) {
    undo.beginUndoGrouping()
    undo.registerUndo(withTarget: self) { m in MainActor.assumeIsolated { run(m) } }
    undo.setActionName(name)
    undo.endUndoGrouping()
  }
  /// Steps on something no longer on show would change it out of sight.
  private func forgetSteps() { if !undo.isUndoing, !undo.isRedoing { undo.removeAllActions() } }

  // MARK: start

  func start() {
    open()
    timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.poll() }
    }
    timer?.tolerance = 0.2
  }

  func open() {
    do {
      let s = try Store()
      store = s
      failure = nil
      seenData = s.db.dataVersion
      library = try s.library()
      let saved = s.setting("app.version")
      let versions = library.flatMap(\.versions)
      let target = versions.first { $0.id == saved } ?? versions.max { $0.lastActivity < $1.lastActivity }
      notesOpen = s.setting("app.notes") == "1"
      if let target { show(version: target.id, restoring: true) } else { ws = nil; removed = try s.removed() }
    } catch {
      failure = error.localizedDescription
    }
    canvas?.reload()
  }

  private func poll() {
    guard let store else { return }
    let now = store.db.dataVersion
    if now != seenData {
      seenData = now
      refresh()
    }
  }

  /// Reads everything again. Keeps the reviewer where they are, even when things around them moved.
  func refresh() {
    guard let store else { return }
    do {
      library = try store.library()
      if managing || library.isEmpty { removed = try store.removed() }
      if managing { measure() }
      guard let old = ws else {
        if let v = library.flatMap(\.versions).max(by: { $0.lastActivity < $1.lastActivity }) { show(version: v.id) }
        canvas?.reload()
        return
      }
      guard library.flatMap(\.versions).contains(where: { $0.id == old.version.id }) else {
        closeEditor()
        let near = library.first { $0.id == old.project.id }?.versions ?? []
        if let v = (near.isEmpty ? library.flatMap(\.versions) : near).max(by: { $0.lastActivity < $1.lastActivity }) { show(version: v.id) } else {
          ws = nil
          forgetSteps()
          screenId = nil
          canvas?.reload()
        }
        return
      }
      let oldOrder = reviewable.map(\.id)
      let next = try store.workspace(old.version.id)
      adopt(next)
      if let id = screenId, !reviewable.contains(where: { $0.id == id }) {
        // Fall back to the next survivor in the old order, then the one before it.
        let at = oldOrder.firstIndex(of: id) ?? 0
        let alive = Set(reviewable.map(\.id))
        screenId = oldOrder[min(at, oldOrder.count)...].first(where: alive.contains) ?? oldOrder.prefix(at).last(where: alive.contains) ?? reviewable.first?.id
      }
      if screenId == nil { screenId = reviewable.first?.id }
      if let id = selectedNoteId, note(id) == nil { selectedNoteId = nil }
      if let id = editingId, note(id) == nil { orphanedDraft(id) }
      if comparing, screen?.previous == nil { comparing = false }
      canvas?.reload()
      if mode == .screen, reviewable.isEmpty, !next.screens.isEmpty {
        // Only steps and decisions are left, and those live on the map.
        mode = .map
        canvas?.modeChanged()
        canvas?.fit()
      }
    } catch {
      failure = error.localizedDescription
    }
  }

  private func orphanedDraft(_ id: String) {
    let text = draft
    editingId = nil
    if !text.isEmpty {
      status = Status(text: "An agent removed this note", action: "Copy text") {
        NSPasteboard.app.clearContents()
        NSPasteboard.app.setString(text, forType: .string)
      }
    }
  }

  private func fail(_ error: Error) {
    status = Status(text: error.localizedDescription.components(separatedBy: "\n").first ?? "Something went wrong")
  }

  /// Takes in what is stored now. Never swaps the picture under someone who is writing about it.
  private func adopt(_ next: Workspace) {
    let was = screen?.latest?.id
    ws = next
    if editingId != nil, olderCaptureId == nil, fixNote == nil, let was, let s = screen, s.latest?.id != was, s.captures.contains(where: { $0.id == was }) { olderCaptureId = was }
    catchUp()
  }

  /// Runs a write, then reads back the result.
  @discardableResult
  private func write(_ body: (Store) throws -> Void) -> Bool {
    guard let store else { return false }
    do {
      try body(store)
      if let v = ws?.version.id { adopt(try store.workspace(v)) }
      library = try store.library()
      return true
    } catch {
      fail(error)
      return false
    }
  }

  // MARK: reading

  var reviewable: [Screen] { ws?.reviewable ?? [] }
  var screen: Screen? { ws?.screen(screenId) }
  var index: Int? { reviewable.firstIndex { $0.id == screenId } }
  func note(_ id: String?) -> Note? { ws?.note(id) }
  func flow(of s: Screen?) -> Flow? { ws?.flow(of: s) }
  func notes(on screenId: String) -> [Note] { ws?.notes(on: screenId) ?? [] }
  func standing(_ s: Screen) -> Standing { ws?.standing(s) ?? .unreviewed }

  /// The branch the version on show came from, or its folder when copies without git need telling apart.
  var placeLabel: String? {
    guard let ws else { return nil }
    return ws.version.placeLabel(among: library.first { $0.id == ws.project.id }?.versions.map(\.version) ?? [ws.version])
  }

  var fixCount: Int { ws?.notes.filter { $0.status == .resolved }.count ?? 0 }

  /// The resolved note being checked. Only while the thing it is about is on show, so a decision never lands on another screen.
  var fixNote: Note? {
    guard notesOpen, filter == .resolved, let n = note(selectedNoteId), n.status == .resolved else { return nil }
    if let sid = n.screenId, reviewable.contains(where: { $0.id == sid }) { return mode == .screen && screenId == sid ? n : nil }
    return mode == .map ? n : nil
  }

  /// Captures on show in Screen, left to right.
  var panes: [Capture] {
    guard mode == .screen, let s = screen else { return [] }
    func cap(_ id: String?) -> Capture? { s.captures.first { $0.id == id } }
    if let n = fixNote, n.screenId == s.id, let before = cap(n.captureId) {
      if let after = cap(n.fixCaptureId) { return [before, after] }
      return [before]
    }
    if comparing, let a = s.previous, let b = s.latest { return [a, b] }
    if let old = cap(olderCaptureId) { return [old] }
    return s.latest.map { [$0] } ?? []
  }

  func target(of n: Note) -> String { ws?.target(of: n) ?? "Note" }
  func scope(of n: Note) -> String? { ws?.scope(of: n) }
  func ordered(_ notes: [Note]) -> [Note] { ws?.ordered(notes) ?? notes }
  func notes(for f: NoteFilter) -> [Note] { ws?.notes(for: f, started: editingId) ?? [] }

  // MARK: moving around

  func show(version id: String, restoring: Bool = false, screen wanted: String? = nil) {
    guard let store else { return }
    closeEditor()
    playback.clear()
    do {
      ws = try store.workspace(id)
    } catch { return fail(error) }
    forgetSteps()
    comparing = false
    olderCaptureId = nil
    selectedNoteId = nil
    checked = []
    let list = reviewable
    let saved = store.setting("app.screen.\(id)")
    screenId = list.first { $0.id == wanted ?? saved }?.id ?? list.first { $0.verdict == .unreviewed }?.id ?? list.first?.id
    mode = list.isEmpty && !(ws?.screens.isEmpty ?? true) ? .map : restoring && store.setting("app.mode") == "map" ? .map : list.isEmpty ? .screen : restoring ? .screen : mode
    store.set("app.version", id)
    canvas?.reload(fresh: true)
    remember()
  }

  private func remember() {
    guard let store, let ws else { return }
    store.set("app.screen.\(ws.version.id)", screenId)
    store.set("app.mode", mode.rawValue)
    store.set("app.notes", notesOpen ? "1" : "0")
  }

  /// Nothing to send means nothing to hand off.
  var canHandOff: Bool { ws?.notes.contains { !$0.isEmpty } ?? false }

  func setMode(_ m: Mode) {
    guard m != mode, ws != nil else { return }
    if m == .screen && reviewable.isEmpty { return }
    closeEditor()
    playback.pause()
    if m == .screen, screen?.captures.isEmpty ?? true { screenId = reviewable.first?.id }
    comparing = false
    olderCaptureId = nil
    mode = m
    canvas?.modeChanged()
    remember()
  }

  func go(to id: String, older: String? = nil, animated: Bool = true) {
    guard let ws, let i = ws.screens.firstIndex(where: { $0.id == id }) else { return }
    let to = ws.screens[i]
    closeEditor()
    leave(for: id)
    if to.kind != .screen || to.captures.isEmpty {
      screenId = id
      if mode == .screen { mode = .map; canvas?.modeChanged() }
      canvas?.centre(on: id)
      return
    }
    let from = index ?? 0
    let same = screenId == id
    screenId = id
    comparing = false
    olderCaptureId = older
    status = nil
    if mode == .map {
      mode = .screen
      canvas?.modeChanged()
    } else if !same {
      canvas?.screenChanged(forward: (index ?? 0) >= from, animated: animated)
    } else {
      canvas?.panesChanged()
    }
    remember()
  }

  /// Moving to something else lets go of the selected note, and of the fixes if you were going through them.
  private func leave(for id: String?) {
    guard let n = note(selectedNoteId), n.screenId != id || id == nil else { return }
    selectedNoteId = nil
    if filter == .resolved { filter = .all; beforeFixes = nil }
  }

  func step(_ by: Int) {
    if let n = fixNote {  // go through the fixes
      let queue = notes(for: .resolved)
      if let i = queue.firstIndex(where: { $0.id == n.id }), queue.indices.contains(i + by) { select(note: queue[i + by].id) }
      return
    }
    guard mode == .screen, let i = index else { return }
    let list = reviewable, j = i + by
    guard list.indices.contains(j) else { return }
    go(to: list[j].id)
  }

  func nextUnreviewed() {
    let list = reviewable
    guard !list.isEmpty else { return }
    let start = (index ?? -1) + 1
    let order = list[min(start, list.count)...] + list[..<min(start, list.count)]
    if let s = order.first(where: { $0.verdict == .unreviewed }) { go(to: s.id) } else { status = Status(text: "Review complete") }
  }

  func toggleCompare() {
    guard mode == .screen, screen?.previous != nil, fixNote == nil else { return }
    closeEditor()
    olderCaptureId = nil
    comparing.toggle()
    canvas?.panesChanged()
  }

  func showLatest() {
    olderCaptureId = nil
    canvas?.panesChanged()
  }

  /// Leaves whatever is on top: editor, comparison, map.
  func escape() {
    if addingMarkTo != nil { addingMarkTo = nil; status = nil } else if editingId != nil { closeEditor() } else if playback.range != nil { clearRange() } else if fixNote != nil { returnFromFixes() } else if comparing { toggleCompare() } else if olderCaptureId != nil { showLatest() } else if mode == .map { setMode(.screen) }
  }

  func open(ref: String) {
    guard let store, let p = Store.parse(ref) else { return }
    if let gone = try? store.deleted(ref) {
      status = Status(text: "", name: (try? store.name(gone)) ?? "This", after: " was deleted", action: "Show deleted") { [weak self] in self?.startManaging(.deleted) }
      return
    }
    do {
      var version: String?
      switch p.table {
      case "version": version = ref
      case "project": version = try store.versions(of: ref).first?.id
      case "flow": version = try store.getFlow(ref)?.versionId
      case "link": version = try store.getLink(ref)?.versionId
      case "screen": version = try store.getScreen(ref)?.versionId
      case "note": version = try store.getNote(ref)?.versionId
      default: return
      }
      guard let version else { return }
      if ws?.version.id != version { show(version: version) } else { refresh() }
      switch p.table {
      case "screen": go(to: ref)
      case "note": setNotes(open: true); select(note: ref)
      case "flow":
        setMode(.map)
        if let s = ws?.screens.first(where: { $0.flowId == ref }) { canvas?.centre(on: s.id) }
      case "link": setMode(.map)
      default: break
      }
    } catch { fail(error) }
  }

  // MARK: verdicts

  func looksGood() {
    guard mode == .screen, let s = screen, fixNote == nil else { return }
    closeEditor()
    let left = notes(on: s.id).filter { $0.status != .closed && !$0.isEmpty }
    if let first = left.first {
      setNotes(open: true)
      filter = .all
      selectedNoteId = first.id
      status = Status(text: "Review remaining notes first")
      return
    }
    let pending = { self.reviewable.contains { $0.verdict == .unreviewed } }
    let before = pending()
    setVerdict(.good, on: s.id)
    if before, !pending() {
      status = Status(text: "Review complete")
      return
    }
    if let i = index, reviewable.indices.contains(i + 1) { step(1) } else if reviewable.contains(where: { $0.verdict == .unreviewed }) {
      status = Status(text: "End of the list", action: "Next unreviewed") { [weak self] in self?.nextUnreviewed() }
    } else {
      status = Status(text: "Review complete")
    }
  }

  func setVerdict(_ v: Verdict, on id: String) {
    guard let old = ws?.screens.first(where: { $0.id == id })?.verdict, old != v else { return }
    if write({ try $0.setVerdict(id, v) }) {
      onUndo("Verdict") { m in m.setVerdict(old, on: id) }
      canvas?.reload()
    }
  }

  // MARK: notes

  func setNotes(open: Bool) {
    guard notesOpen != open else { return }
    if !open, filter == .resolved { filter = .all; beforeFixes = nil }
    notesOpen = open
    canvas?.panesChanged()
    remember()
  }

  func setFilter(_ f: NoteFilter) {
    guard f != filter else { return }
    closeEditor()
    if f == .resolved { beforeFixes = (screenId, mode) }
    filter = f
    if f == .resolved {
      let list = notes(for: .resolved)
      if note(selectedNoteId)?.status != .resolved { selectedNoteId = nil }
      if let n = note(selectedNoteId) ?? list.first { reveal(n) }
    } else {
      canvas?.panesChanged()
    }
  }

  func reviewFixes() {
    if filter == .resolved { filter = .all }
    if !notesOpen { setNotes(open: true) }
    setFilter(.resolved)
  }

  func returnFromFixes() {
    let back = beforeFixes
    beforeFixes = nil
    filter = .all
    selectedNoteId = nil
    if let m = back?.mode, m == .map { mode = .screen; setMode(.map) } else if let s = back?.screen { go(to: s) }
    canvas?.panesChanged()
  }

  func select(note id: String) {
    closeEditor()
    guard let n = note(id) else { return }
    if filter == .resolved, n.status != .resolved { filter = .all }
    if filter == .open, !n.needsAgent { filter = .all }
    if n.status == .closed { filter = .closed }
    reveal(n)
  }

  private func reveal(_ n: Note) {
    selectedNoteId = n.id
    if !n.marks.isEmpty { marksHidden = false }
    if let sid = n.screenId, let s = ws?.screens.first(where: { $0.id == sid }), s.kind == .screen, let latest = s.latest {
      let checking = filter == .resolved && n.status == .resolved  // shows both captures by itself
      let older = !checking && n.captureId != latest.id && s.captures.contains { $0.id == n.captureId } ? n.captureId : nil
      go(to: sid, older: older)
      if n.time != nil || playback.playing { playback.pause() }
      if let t = n.time {
        if let u = n.until { playback.restore(t, u); rangeNoteId = n.id } else { releaseRange(); playback.select(nil) }
        playback.seek(n.shownAt ?? t)
      } else {
        clearRange()
        if let t = n.markedAt { playback.seek(t) }
      }
      canvas?.reveal(marks: n)
    } else {
      if mode != .map { setMode(.map) }
      canvas?.centre(onNote: n)
    }
    canvas?.panesChanged()
  }

  /// A mark was drawn. Saves it at once, then opens the text box.
  func add(mark: Mark, screen sid: String, capture: Capture, time: Double?) {
    if let id = addingMarkTo, let n = note(id), n.captureId == capture.id {
      addingMarkTo = nil
      status = nil
      let first = n.marks.isEmpty
      if first, let time { includeInRange(time) }
      undo.beginUndoGrouping()
      setMarks(n.marks + [mark], on: id, markedAt: first ? time : nil)
      if first { saveRange() } else if let t = n.shownAt { playback.seek(t) }  // marks of one note share a frame
      undo.setActionName("Edit Mark")
      undo.endUndoGrouping()
      edit(note: id)
      return
    }
    addingMarkTo = nil
    closeEditor()
    if mode == .map { screenId = sid }
    if let time { includeInRange(time) }
    create(target: .screen, screenId: sid, captureId: capture.id, marks: [mark], span: capture.kind == .video ? time.map { span(at: $0) } : nil, markedAt: time)
    warmText(capture)
  }

  func addScreenNote() {
    guard let s = screen else { return }
    let cap = panes.last ?? s.latest
    closeEditor()
    create(target: .screen, screenId: s.id, captureId: cap?.id, span: cap?.kind == .video ? span(at: playback.time) : nil)
  }
  func addMomentNote() { clearRange(); addScreenNote() }
  func addWholeNote() {
    guard let s = screen, let cap = panes.last, cap.kind == .video else { return }
    closeEditor()
    playback.pause()
    create(target: .screen, screenId: s.id, captureId: cap.id)
  }

  /// The stretch that is picked, or else just this moment.
  private func span(at t: Double) -> Store.Span {
    guard mode == .screen, let r = playback.range else { return Store.Span(t) }
    return Store.Span(r.lowerBound, r.upperBound)
  }
  /// Lets go of the picked stretch. The note it came from keeps it.
  func clearRange() { rangeNoteId = nil; playback.select(nil) }
  func releaseRange() { rangeNoteId = nil }
  // Moving the ends from the keyboard starts a new stretch, unless the note that has this one is open.
  func startRange() { setEnd(true) }
  func endRange() { setEnd(false) }
  private func setEnd(_ first: Bool) {
    playback.pause()
    if markFrame != nil, let r = playback.range {
      let to = allowed(first, playback.time)
      playback.select(first ? r.upperBound : r.lowerBound, to)
      playback.seek(to)
    } else if first { playback.setStart() } else { playback.setEnd() }
    saveRange()
  }
  /// The frame the marks were drawn on, for the note whose stretch is picked.
  private var markFrame: Double? { note(rangeNoteId).flatMap { $0.marks.isEmpty ? nil : $0.markedAt } }
  /// Marks only show inside their stretch, so neither end moves past the frame they were drawn on.
  func allowed(_ first: Bool, _ t: Double) -> Double { markFrame.map { first ? min(t, $0) : max(t, $0) } ?? t }
  /// Stepping can leave the stretch. Drawing out there makes it reach that frame.
  private func includeInRange(_ t: Double) {
    if mode == .screen, let r = playback.range, !r.contains(t) { playback.select(min(r.lowerBound, t), max(r.upperBound, t)) }
  }
  /// The ends of a note's stretch were moved.
  func saveRange() { if let id = rangeNoteId, let r = playback.range { setSpan(Store.Span(r.lowerBound, r.upperBound), on: id) } }
  private func setSpan(_ s: Store.Span, on id: String) {
    guard let n = note(id), let t = n.time else { return }
    let old = Store.Span(t, n.until)
    guard old != s, write({ try $0.setNote(id, span: s) }) else { return }
    onUndo("Change Range") { m in
      m.setSpan(old, on: id)
      if m.rangeNoteId == id, let to = old.to { m.playback.restore(old.from, to) }
    }
    canvas?.layoutScene()
  }
  func addVersionNote() { closeEditor(); if mode != .map { setMode(.map) }; create(target: .version) }
  func addFlowNote(_ id: String?) {
    guard let id = id ?? screen?.flowId else { return }
    closeEditor()
    if mode != .map { setMode(.map) }
    create(target: .flow, flowId: id)
  }
  func addLinkNote(_ id: String) { closeEditor(); create(target: .link, linkId: id) }

  private func create(
    target: NoteTarget, screenId sid: String? = nil, flowId: String? = nil, linkId: String? = nil, captureId: String? = nil, marks: [Mark] = [],
    span: Store.Span? = nil, markedAt: Double? = nil
  ) {
    guard let v = ws?.version.id else { return }
    var made: Note?
    let before = ws?.screens.first { $0.id == sid }?.verdict
    let ok = write { s in
      made = try s.addNote(versionId: v, target: target, screenId: sid, flowId: flowId, linkId: linkId, captureId: captureId, marks: marks, time: span?.from, until: span?.to, markedAt: span?.to == nil ? nil : markedAt)
      if let sid, before != .needsWork, !marks.isEmpty { try s.setVerdict(sid, .needsWork) }
    }
    guard ok, let made else { return }
    if made.until != nil { rangeNoteId = made.id }
    onUndo("Add Note") { m in m.removeNote(made.id, verdict: before) }
    edit(note: made.id)
  }

  func edit(note id: String) {
    if editingId == id { canvas?.focusEditor(); return }
    closeEditor()
    guard let n = note(id) else { return }
    load(draft: n.body)
    if notesOpen, filter == .closed && n.status != .closed || filter == .resolved && n.status != .resolved || filter == .open && !n.needsAgent || n.isEmpty { filter = .all }
    selectedNoteId = id
    editingId = id
    editInPanel = false
    canvas?.layoutScene()
    canvas?.focusEditor()
  }

  private func load(draft text: String) {
    loadingDraft = true
    (draft, draftStart) = (text, text)
    loadingDraft = false
  }
  /// The open note was changed on the iPhone. A text box nobody typed in follows. One that was typed in stays as it is, and `flush` keeps the words of both.
  private func catchUp() {
    guard let n = note(editingId), draft == draftStart, n.body != draft, !n.body.hasSuffix("\n\n" + draft) else { return }
    load(draft: n.body)
  }

  private func scheduleSave() {
    saveTask?.cancel()
    saveTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      if !Task.isCancelled { self?.flush() }
    }
  }

  /// Writes the text box now. Returns false, and keeps the text, when that fails.
  @discardableResult
  func flush() -> Bool {
    saveTask?.cancel()
    guard let id = editingId, let n = note(id), draft != draftStart, let store else { return true }
    do {
      try store.setNote(id, body: Change.join(try store.getNote(id)?.body ?? n.body, was: draftStart, body: draft))
      draftStart = draft
      if n.target == .screen, let sid = n.screenId, ws?.screens.first(where: { $0.id == sid })?.verdict != .needsWork, n.needsAgent {
        try store.setVerdict(sid, .needsWork)
      }
      if let v = ws?.version.id { adopt(try store.workspace(v)) }
      saveError = nil
      return true
    } catch {
      saveError = error.localizedDescription
      return false
    }
  }

  func closeEditor() {
    guard let id = editingId else { return }
    guard flush() else { return }
    editingId = nil
    if rangeNoteId == id { clearRange() }
    if let n = note(id), n.isEmpty, n.replies.isEmpty { write { try $0.remove(id) }; if selectedNoteId == id { selectedNoteId = nil } }
    canvas?.layoutScene()
    canvas?.takeFocus()
  }

  func armExtraMark(_ id: String) {
    guard let n = note(id), n.screenId != nil else { return }
    if tool == .select { tool = .pin }
    select(note: id)
    addingMarkTo = id
    status = Status(text: "Draw the next mark for note \(id.dropFirst())")
  }

  func setMarks(_ marks: [Mark], on id: String, markedAt: Double? = nil) {
    guard let n = note(id) else { return }
    let old = n.marks, was = n.markedAt, at = marks.isEmpty ? nil : markedAt ?? was
    if marks.isEmpty, n.body.isEmpty, n.replies.isEmpty { return removeNote(id) }
    if write({ try $0.setNote(id, marks: marks, markedAt: .some(at)) }) {
      onUndo("Edit Mark") { m in m.setMarks(old, on: id, markedAt: was) }
      canvas?.layoutScene()
    }
  }

  /// The notes a clear would take: on one screen, in this version, or in all versions of the project.
  func clearable(_ screen: String?, everywhere: Bool) -> [Note] {
    guard let store, let ws else { return [] }
    let all = library.first { $0.id == ws.project.id }?.versions.map(\.id) ?? []
    return (try? store.reviewerNotes(screen: screen, versions: everywhere && screen == nil ? all : [ws.version.id])) ?? []
  }
  func startClearing(_ screen: String?) {
    closeEditor()
    playback.pause()
    tips.dismiss()
    clearing = Clearing(screen: screen)
  }
  func clear(_ ids: [String]) {
    var out = Store.Cleared()
    guard !ids.isEmpty, write({ out = try $0.clearNotes(ids) }) else { return }
    let gone = Set(out.notes)
    if let id = selectedNoteId, gone.contains(id) { selectedNoteId = nil }
    if let id = addingMarkTo, gone.contains(id) { addingMarkTo = nil }
    if let id = rangeNoteId, gone.contains(id) { clearRange() }
    checked.subtract(gone)
    replies = replies.filter { !gone.contains($0.key) }
    onUndo("Clear Notes") { m in
      m.write { try $0.putBack(out) }
      m.onUndo("Clear Notes") { m in m.clear(out.notes) }
      m.canvas?.reload()
    }
    if filter == .resolved, notes(for: .resolved).isEmpty { returnFromFixes() }
    canvas?.reload()
    status = Status(text: "\(out.notes.count) \(out.notes.count == 1 ? "note" : "notes") cleared", action: "Undo") { [weak self] in
      if let self, self.undo.undoActionName == "Clear Notes" { self.undo.undo() }
    }
  }

  // MARK: projects, and deleting

  func startManaging(_ tab: Manager.Tab = .projects) {
    guard store != nil else { return }
    (switcherOpen, screenListOpen) = (false, false)
    closeEditor()
    playback.pause()
    tips.dismiss()
    status = nil
    manager.tab = tab
    manager.query = [:]
    if let ws { manager.expanded = [ws.project.id]; manager.cursor = [.projects: ws.version.id] } else { manager.cursor = [:] }
    managing = true
    refresh()
  }
  func leaveManaging(for version: String) {
    finishNaming(leaving: true)
    (switcherOpen, managing) = (false, false)
    if version != ws?.version.id { show(version: version) }
  }

  /// Sizes come from the disk, so another connection reads them off the main thread.
  private func measure() {
    guard let home = store?.home else { return }
    measuring?.cancel()
    measuring = Task { [weak self] in
      let u = await Task.detached(priority: .userInitiated) { try? Store(home: home).usage() }.value
      if !Task.isCancelled, let u { self?.usage = u }
    }
  }

  func startNaming(_ id: String) {
    guard let name = try? store?.name(id) else { return }
    if !managing { startManaging() }
    if let p = library.first(where: { p in p.versions.contains { $0.id == id } }) { manager.expanded.insert(p.id) }
    manager.cursor[.projects] = id
    manager.naming = Manager.Naming(ref: id, text: name)
  }
  /// Leaving the field keeps a good name and drops a bad one.
  func finishNaming(leaving: Bool = false) {
    guard let store, let n = manager.naming else { return }
    if leaving, n.restoring { manager.naming = nil; return }
    do {
      if n.restoring {
        let name = try store.putBack(n.ref, as: n.text)
        manager.naming = nil
        report("Restored as ", name)
        return refresh()
      }
      let old = try store.name(n.ref)
      if n.text != old { try setName(n.text, of: n.ref, was: old) }
      manager.naming = nil
    } catch {
      if leaving { manager.naming = nil } else { manager.naming?.error = error.localizedDescription }
    }
  }
  private func setName(_ name: String, of ref: String, was: String) throws {
    try store?.rename(ref, to: name)
    if let v = ws?.version.id, let next = try store?.workspace(v) { adopt(next) }
    onUndo("Rename") { m in do { try m.setName(was, of: ref, was: name) } catch { m.fail(error) } }
    refresh()
  }

  /// The question that is open, wherever it is asked.
  var question: Question? {
    get { managing ? manager.question : asking }
    set { if managing { manager.question = newValue } else { asking = newValue } }
  }
  private func question(delete ref: String) -> Question? {
    guard let store, let kind = Store.parse(ref)?.table, (try? store.deleted(ref)) == .some(nil), let c = try? store.contents(ref), let name = try? store.name(ref) else { return nil }
    let project = library.first { $0.versions.contains { $0.id == ref } }?.project.name ?? ""
    return Question(refs: [ref], kind: Removed.Kind(rawValue: kind) ?? .screen, name: name, project: project, contents: c)
  }
  private func question(forGood refs: [String]) -> Question? {
    let rows = removed.filter { refs.contains($0.id) }
    guard rows.count == refs.count, let first = rows.first, let all = try? store?.everything(refs) else { return nil }
    return Question(refs: rows.map(\.id), kind: first.kind, name: first.name, project: "", place: place(of: first), contents: all, forever: true, called: rows.count == 1 ? kind(of: first) : nil, archived: rows.count { !$0.deleted })
  }
  private func twins(of r: Removed) -> [Removed] { removed.filter { $0.id != r.id && $0.kind == r.kind && $0.name == r.name && $0.place == r.place } }
  /// "screen", or "screen s35" when even the minute it was deleted does not tell it from another one.
  func kind(of r: Removed) -> String { twins(of: r).contains { moment($0.at) == moment(r.at) } ? "\(r.kind.word) \(r.id)" : r.kind.word }
  /// Where a deleted thing was, with the time when that alone does not tell it from another one.
  func place(of r: Removed, inRow: Bool = false) -> String {
    return [r.place, twins(of: r).isEmpty ? "" : inRow ? "at \(clock(r.at))" : "\(r.deleted ? "Deleted" : "Archived") \(moment(r.at))"].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
  }
  func ask(delete ref: String?) {
    guard let ref else { return }
    (switcherOpen, screenListOpen) = (false, false)
    closeEditor()
    playback.pause()
    tips.dismiss()
    manager.naming = nil
    question = question(delete: ref)
  }
  func askForGood(_ rows: [Removed]) {
    manager.naming = nil
    question = question(forGood: rows.map(\.id))
  }
  /// Only what the question said. If something changed just now, it shows that and waits for another click.
  func confirm(_ q: Question) {
    refresh()
    let now = q.forever ? question(forGood: q.refs.count > 1 ? removed.map(\.id) : q.refs) : question(delete: q.refs[0])
    guard now == q else { question = now; return }
    if q.forever { return erase(q.refs) }
    question = nil
    delete(q.refs[0], kind: q.kind)
  }

  private func report(_ text: String, _ name: String = "", _ after: String = "", action: String? = nil, run: (@MainActor () -> Void)? = nil) {
    let s = Status(text: text, name: name, after: after, action: action, run: run)
    status = s
    AccessibilityNotification.Announcement(s.text).post()
  }

  private func delete(_ ref: String, kind: Removed.Kind) {
    closeEditor()
    guard let store, let name = try? store.name(ref) else { return }
    let was = (version: ws?.version.id, screen: screenId), step = "Delete \(kind.word.capitalized)"
    let gone: [String]
    do { gone = try store.delete([ref]) } catch { return fail(error) }
    if gone.isEmpty { return }
    refresh()  // still knows the order things were in, so it can move on to the next one
    let moved = was.version != ws?.version.id || was.screen != screenId
    undoable.formUnion(gone)
    onUndo(step) { m in
      m.write { s in for r in gone { try s.putBack(r) } }
      m.refresh()
      if moved, let v = was.version { m.comeBack(v, was.screen) }
      m.onUndo(step) { m in m.delete(ref, kind: kind) }
      m.report("", name, " restored")
    }
    report("", name, " deleted", action: "Undo") { [weak self] in if let self, self.undo.undoActionName == step { self.undo.undo() } }
  }
  /// Undo also takes you back to what was on show.
  private func comeBack(_ version: String, _ screen: String?) {
    if ws?.version.id != version { return show(version: version, screen: screen) }
    guard let screen, screen != screenId, ws?.screens.contains(where: { $0.id == screen }) ?? false else { return }
    if mode == .screen { go(to: screen) } else { screenId = screen; canvas?.reload() }
  }

  func putBack(_ r: Removed) {
    guard let store else { return }
    do {
      let free = try store.nameWhenPutBack(r.id)
      if free != r.name { manager.cursor[.deleted] = r.id; manager.naming = Manager.Naming(ref: r.id, text: free, restoring: true); return }
      try store.putBack(r.id)
      report("", r.name, " restored")
    } catch { fail(error) }
    refresh()
  }

  private func erase(_ refs: [String]) {
    guard let home = store?.home, !erasing else { return }
    erasing = true
    Task { [weak self] in
      let r = await Task.detached(priority: .userInitiated) { Result { try Store(home: home).erase(refs) } }.value
      guard let self else { return }
      erasing = false
      question = nil
      // A step that would put it back has nothing left to put back.
      if !undoable.isDisjoint(with: refs) { undo.removeAllActions(); undoable = [] }
      refresh()
      switch r {
      case .success(let e): report(e.skipped.isEmpty ? e.bytes > 0 ? "\(sized(e.bytes)) freed" : "Deleted for good" : "\(sized(e.bytes)) freed. \(counted(e.skipped.count, "backup")) could not be changed and still \(e.skipped.count == 1 ? "has" : "have") a copy")
      case .failure(let error): fail(error)
      }
      if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }
  }
  /// Quitting waits until everything is gone.
  @ObservationIgnored var quitting = false

  /// Archives, so an agent or Undo can bring it back.
  func removeNote(_ id: String, verdict: Verdict? = nil) {
    if editingId == id { _ = flush(); editingId = nil }
    let sid = note(id)?.screenId
    let current = ws?.screens.first { $0.id == sid }?.verdict
    guard
      write({ s in
        try s.setArchived(id, true)
        if let sid, let verdict { try s.setVerdict(sid, verdict) }
      })
    else { return }
    if selectedNoteId == id { selectedNoteId = nil }
    checked.remove(id)
    onUndo("Delete Note") { m in m.restoreNote(id, screen: sid, verdict: current) }
    canvas?.layoutScene()
    canvas?.takeFocus()
  }

  private func restoreNote(_ id: String, screen sid: String?, verdict: Verdict?) {
    write { s in
      try s.setArchived(id, false)
      if let sid, let verdict { try s.setVerdict(sid, verdict) }
    }
    onUndo("Add Note") { m in m.removeNote(id) }
    canvas?.layoutScene()
  }

  // Anything typed in the reply box goes with the decision.
  func accept(_ id: String) {
    let text = replies[id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    settle(id, name: "Accept Fix") { s in
      try s.db.transaction {
        if !text.isEmpty { _ = try s.addReply(id, text, author: "reviewer") }
        try s.accept(id)
      }
    }
  }
  func reopen(_ id: String) {
    let text = replies[id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    settle(id, name: "Reopen Note") { try $0.reopen(id, reply: text) }
  }

  private func settle(_ id: String, name: String, _ body: (Store) throws -> Void) {
    guard let n = note(id) else { return }
    let inQueue = fixNote?.id == id
    let queue = notes(for: .resolved)
    let at = queue.firstIndex { $0.id == id } ?? 0
    guard write(body) else { return }
    replies[id] = nil
    canvas?.takeFocus()
    onUndo(name) { m in
      m.write { try $0.edit(id, ["status": n.status.rawValue, "assignee": n.assignee]) }
      if m.filter == .resolved, let back = m.note(id) { m.reveal(back) } else { m.canvas?.panesChanged() }
    }
    if inQueue {
      let rest = notes(for: .resolved)
      if let next = rest.indices.contains(at) ? rest[at] : rest.last { reveal(next) } else {
        selectedNoteId = nil
        olderCaptureId = nil  // the accepted capture is the one to look at now
        canvas?.panesChanged()
      }
    } else {
      canvas?.panesChanged()
    }
  }

  func sendReply(_ id: String) {
    let t = replies[id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty || write({ _ = try $0.addReply(id, t, author: "reviewer") }) { replies[id] = nil }
  }

  // MARK: background

  /// Reads the words on a capture with notes, so agents get them without waiting.
  /// A separate process does it: the first read on a Mac takes half a minute and blocks other text reading in the same process.
  private func warmText(_ c: Capture) {
    guard let store, !store.hasText(c), warming.insert(c.id).inserted else { return }
    let here = Bundle.main.executableURL?.deletingLastPathComponent()
    #if DEBUG
      let e = ProcessInfo.processInfo.environment
      if e["REDDLE_DRIVE"] != nil, e["REDDLE_READ"] == nil { return }  // a new build takes half a minute, too much for every test
    #endif
    guard let tool = [here?.appendingPathComponent("../Helpers/reddle"), here?.appendingPathComponent("reddle")].compactMap({ $0 }).first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { return }
    let p = Process()
    p.executableURL = tool
    p.arguments = ["read-text", c.id]
    p.environment = ProcessInfo.processInfo.environment.merging(["REDDLE_HOME": store.home.path]) { $1 }
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.qualityOfService = .utility
    p.terminationHandler = { [weak self] p in
      if p.terminationStatus != 0 { Task { @MainActor in self?.warming.remove(c.id) } }  // the next note on this capture tries again
    }
    try? p.run()
  }

  private func fadeStatus() {
    statusTask?.cancel()
    guard let s = status, addingMarkTo == nil else { return }
    statusTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(s.action == nil ? 1.8 : 5))
      if !Task.isCancelled { self?.status = nil }
    }
  }
}

extension NSPasteboard {
  /// The clipboard. Test runs get their own so they never replace what you copied.
  static let app: NSPasteboard = {
    #if DEBUG
      if ProcessInfo.processInfo.environment["REDDLE_DRIVE"] != nil { return NSPasteboard(name: NSPasteboard.Name("reddle-test-\(ProcessInfo.processInfo.processIdentifier)")) }
    #endif
    return .general
  }()
}
