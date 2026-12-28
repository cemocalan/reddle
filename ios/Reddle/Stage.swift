import Observation
import ReddleCore
import ReddleLink
import SwiftUI

typealias Screen = ReddleCore.Screen
typealias Capture = ReddleCore.Capture

enum Tool: String, CaseIterable {
  case pin, box, ellipse, arrow, pen
  var title: String { switch self { case .pin: "Pin"; case .box: "Rectangle"; case .ellipse: "Ellipse"; case .arrow: "Arrow"; case .pen: "Draw" } }
  var symbol: String { switch self { case .pin: "mappin"; case .box: "rectangle"; case .ellipse: "oval"; case .arrow: "arrow.up.right"; case .pen: "pencil" } }
}

/// What one finger on the capture does.
enum Hand: Equatable {
  case look
  /// With a note, the mark becomes part of it.
  case draw(note: String?)
  case move(note: String)
}

enum Side { case before, after }

/// A sheet over the workspace.
enum Sheet: Identifiable, Equatable {
  case projects, screens, connection, handOff, download, downloads
  case notes(scope: Scope?), note(String), pile([String]), pick(Pick), reopen(String)
  enum Pick: Equatable { case flow, link }
  var id: String { "\(self)" }
}
/// The one thing on the map whose notes are listed.
enum Scope: Equatable { case flow(String), link(String), screen(String), node(String) }

/// What is on show and what the reviewer is doing with it.
@MainActor @Observable final class Stage {
  let desk: Desk
  let review: Review
  let playback = Playback()
  @ObservationIgnored let images: ImageStore
  @ObservationIgnored weak var scene: SceneView?

  var tool = Tool.pin
  var hand = Hand.look { didSet { if hand != oldValue { movingMark = nil } } }
  /// Which mark of the note is being moved.
  var movingMark: Int?
  var marksHidden = false
  var sheet: Sheet? { didSet { if sheet == nil { notesFirst = false } } }
  /// The list of notes is open because they stand in the way of approving the screen.
  var notesFirst = false
  /// The sheet is only half the height, and the capture shows above it.
  var halfSheet = false
  var side = Side.after
  /// Held down to see it for a moment.
  var peek: Side?
  var comparing = false { didSet { if comparing != oldValue { (side, peek, paired) = (.after, nil, false) } } }
  /// Both at once, next to each other. Only when there is room.
  var paired = false
  func togglePair() {
    paired.toggle()
    UIAccessibility.post(notification: .layoutChanged, argument: nil)
    UIAccessibility.post(notification: .announcement, argument: paired ? "Side by side" : shownSide == .before ? "Before" : "After")
  }
  /// The note whose stretch is picked on the timeline.
  var rangeNote: String?
  var deleting: String?
  /// Choosing a Mac, the first time or again.
  var connecting = false
  /// An address that came from outside and still needs a yes.
  var wanted: String?
  /// Where to go back to when the fixes are done.
  @ObservationIgnored private var before: (screen: String?, older: String?, map: Bool, sheet: Sheet?, time: Double)?
  @ObservationIgnored private var loaded: Set<String> = []

  init(home: URL) {
    desk = Desk(home: home)
    review = Review(desk: desk, home: home)
    images = ImageStore(files: desk.files)
    desk.files.onCompleted = { [weak self] _ in
      guard let self else { return }
      if self.sheet != .downloads { self.review.say("Download complete") }
    }
    syncReleasedSuppression()
  }

  // MARK: what is on show

  var fixing: Bool { review.run != nil }
  var shownSide: Side { peek ?? side }

  /// The two captures that can be switched between, when there are two.
  var pair: (before: Capture, after: Capture)? {
    if fixing {
      guard let n = review.fix, let s = review.ws?.screen(n.screenId), let after = s.captures.first(where: { $0.id == n.fixCaptureId }) else { return nil }
      let i = s.captures.firstIndex { $0.id == after.id } ?? 0
      guard let before = s.captures.first(where: { $0.id == n.captureId }) ?? (i > 0 ? s.captures[i - 1] : nil), before.id != after.id else { return nil }
      return (before, after)
    }
    if comparing, let s = review.screen, let a = s.previous, let b = s.latest { return (a, b) }
    return nil
  }
  var shown: Capture? {
    if let p = pair { return shownSide == .before ? p.before : p.after }
    if fixing {
      guard let n = review.fix, let s = review.ws?.screen(n.screenId) else { return nil }
      return s.captures.first { $0.id == n.captureId } ?? s.latest
    }
    return review.capture
  }
  /// The capture is here and can be judged.
  var canJudge: Bool { shown != nil && mediaState == .ready }
  /// Kept up to date by the scene.
  var mediaState = ImageStore.State.loading
  var isVideo: Bool { shown?.kind == .video || pair.map { $0.before.kind == .video || $0.after.kind == .video } ?? false }

  /// Notes that show marks on a capture right now.
  func marked(on c: Capture) -> [Note] {
    guard let ws = review.ws else { return [] }
    let t = playback.time, writing = review.writing?.note.map(desk.real)
    return ws.notes.filter { n in
      guard n.captureId == c.id, !n.marks.isEmpty else { return false }
      if fixing { if n.id != review.fix?.id { return false } } else if n.status == .closed, n.id != review.selected.map(desk.real) { return false }
      guard c.kind == .video, let at = n.time else { return true }
      if n.id == writing { return true }
      return n.until.map { t >= at - 0.02 && t <= $0 + 0.02 } ?? (abs(t - (n.shownAt ?? at)) <= 0.35)
    }
  }

  /// Two tall captures next to each other need a phone on its side.
  var canPair: Bool {
    guard fixing || comparing, let p = pair, let v = scene?.viewport else { return false }
    return p.before.aspect < 1 && p.after.aspect < 1 && (v.width - 12) / 2 >= 300
  }

  private var videos: [Capture] { (pair.map { [$0.before, $0.after] } ?? shown.map { [$0] } ?? []).filter { $0.kind == .video } }

  /// Opens the players for what is on show, once the files are here.
  func prepareVideo() {
    let want = videos
    let ids = Set(want.map(\.id))
    guard ids != loaded else { return }
    loaded = ids
    rangeNote = nil
    playback.clear()
    guard !want.isEmpty else { return playback.load([]) }
    guard want.allSatisfy({ !images.isWithheld($0, width: nil) }) else { loaded = []; return }
    Task {
      do {
        var local: [Capture] = []
        for c in want { var c = c; c.file = try await desk.files.get(c).path; local.append(c) }
        guard loaded == ids else { return }
        let t = fixing ? review.fix.flatMap { $0.shownAt ?? $0.time } : review.time
        playback.load(local, passing: fixing)
        // A fix always starts at the moment its note is about. A frame from somewhere else would look just as right.
        if let t, fixing || playback.time == 0 { playback.seek(t) }
        if !fixing, let r = resume { if r.screen == shown?.screenId { playback.seek(r.time) }; resume = nil }
        videoFailed = false
        scene?.setNeedsLayout()
      } catch { if loaded == ids { loaded = []; videoFailed = true } }
    }
  }
  /// Where the video was before the fixes.
  @ObservationIgnored private var resume: (screen: String, time: Double)?
  var videoFailed = false
  /// False for a moment after a decision.
  var settled = true
  func tryVideoAgain() { loaded = []; videoFailed = false; prepareVideo() }

  // MARK: moving around

  /// Everything that belongs to one capture ends when another one comes.
  private func settle() {
    playback.pause()
    review.finishWriting()
    (hand, comparing, rangeNote) = (.look, false, nil)
    playback.select(nil)
  }
  func step(_ by: Int) {
    guard let s = review.neighbour(by) else { return }
    settle()
    scene?.slide(forward: by > 0)
    review.go(to: s.id)
  }
  func go(to id: String, older: String? = nil) {
    settle()
    if !review.onMap, id != review.screenId { scene?.slide(forward: (review.reviewable.firstIndex { $0.id == id } ?? 0) > (review.index ?? 0)) }
    review.go(to: id, older: older)
    show(map: false)
  }
  func show(map: Bool) {
    guard review.onMap != map else { return }
    settle()
    scene?.fly(toMap: map)
    review.onMap = map
  }
  func judge(_ v: Verdict) {
    let was = review.screenId
    settle()
    switch review.judge(v, seen: shown?.id) {
    case .notesFirst: notesFirst = true; sheet = .notes(scope: review.screenId.map { .screen($0) })
    case .done, .changed: break
    }
    if review.screenId != was { scene?.slide(forward: true) }
  }

  /// Shows what a note is about: its capture, moment and marks, or its place on the map.
  func reveal(_ id: String) {
    guard let n = review.note(id) else { return }
    review.selected = n.id
    if !n.marks.isEmpty { marksHidden = false }
    if let s = review.ws?.screen(n.screenId), s.kind == .screen, !s.captures.isEmpty {
      go(to: s.id, older: n.captureId)
      if let t = n.time {
        review.time = n.shownAt ?? t
        if let u = n.until { playback.restore(t, u); rangeNote = n.id }
        playback.seek(n.shownAt ?? t)
      }
      scene?.reveal(n)
    } else {
      show(map: true)
      scene?.centre(on: n)
    }
  }

  // MARK: marking and writing

  func startMarking(note: String? = nil) {
    guard canJudge else { return }
    playback.pause()
    marksHidden = false
    review.pinned = shown?.id
    hand = .draw(note: note)
  }
  func stopMarking() {
    let note: String? = switch hand { case .draw(let n): n; case .move(let n): n; case .look: nil }
    hand = .look
    if let note { review.write(note: note) } else { review.pinned = nil }
  }

  /// The stretch that is picked, or else just this moment.
  private func span(_ c: Capture?) -> (Double?, Double?) {
    guard c?.kind == .video else { return (nil, nil) }
    return playback.range.map { ($0.lowerBound, $0.upperBound) } ?? (playback.time, nil)
  }

  func add(_ mark: Mark, on c: Capture) {
    guard let s = review.ws?.screen(c.screenId) else { return }
    let t = c.kind == .video ? playback.time : nil
    if case .draw(let id?) = hand, let n = review.note(id), n.captureId == c.id {
      if n.marks.isEmpty, let t, let from = n.time, let to = n.until, !(from...to).contains(t) { review.set(from: min(from, t), to: max(to, t), on: id) }
      review.set(marks: n.marks + [mark], on: id, markedAt: n.marks.isEmpty ? t : nil, name: "Add Mark")
      hand = .look
      review.write(note: id)
      return
    }
    if let t, let r = playback.range, !r.contains(t) { playback.select(min(r.lowerBound, t), max(r.upperBound, t)) }
    let (from, to) = span(c)
    hand = .look
    review.write(Change.Draft(versionId: s.versionId, target: .screen, screenId: s.id, captureId: c.id, marks: [mark], time: from, until: to, markedAt: to == nil ? nil : t))
    if to != nil { rangeNote = review.writing?.note }
  }
  func addScreenNote(whole: Bool = false) {
    guard let s = review.screen else { return }
    playback.pause()
    show(map: false)
    hand = .look
    let c = shown, (from, to) = whole ? (nil, nil) : span(c)
    review.write(Change.Draft(versionId: s.versionId, target: .screen, screenId: s.id, captureId: c?.id, time: from, until: to))
  }
  func addVersionNote() { graph { Change.Draft(versionId: $0, target: .version) } }
  func addNote(flow id: String) { graph { Change.Draft(versionId: $0, target: .flow, flowId: id) } }
  func addNote(link id: String) { graph { Change.Draft(versionId: $0, target: .link, linkId: id) } }
  func addNote(node id: String) { graph { Change.Draft(versionId: $0, target: .screen, screenId: id) } }
  private func graph(_ make: (String) -> Change.Draft) {
    guard let v = review.ws?.version.id else { return }
    sheet = nil
    show(map: true)
    review.write(make(v))
  }
  func edit(_ id: String) {
    sheet = nil
    reveal(id)
    review.write(note: id)
  }
  /// Closing the text box. A note that lost everything in it asks first.
  func finishWriting() {
    if review.isEmptied { deleting = review.writing?.note } else {
      let ranged = review.writing?.draft.until != nil
      review.finishWriting()
      if ranged { rangeNote = nil; playback.select(nil) }
    }
  }

  // MARK: fixes

  func startFixes(at id: String? = nil) {
    let back = (review.screenId, review.capture?.id == review.screen?.latest?.id ? nil : review.capture?.id, review.onMap, sheet, playback.time)
    settle()
    review.startRun(at: id)
    guard fixing else { return }
    before = back
    (sheet, side, peek, paired) = (nil, .after, nil, false)
    showFix()
  }
  /// The map shows what a note is about when that is not a screen.
  func showFix() {
    (side, peek) = (.after, nil)
    guard let n = review.fix else { return }
    review.selected = n.id
    if let t = n.shownAt ?? n.time, Set(videos.map(\.id)) == loaded { playback.seek(t) }  // otherwise once it is loaded
    if let s = review.ws?.screen(n.screenId), !s.captures.isEmpty { review.onMap = false } else {
      review.onMap = true
      scene?.centre(on: n)
    }
  }
  func endFixes(returning: Bool = true) {
    review.endRun()
    playback.pause()
    paired = false
    if let b = before {
      if let s = b.screen { review.go(to: s, older: b.older); resume = (s, b.time) }
      review.onMap = b.map
      if let r = resume, Set(videos.map(\.id)) == loaded { playback.seek(r.time); resume = nil }
      if returning, let s = b.sheet, review.message == nil { sheet = s }
    }
    before = nil
  }

  func undo() {
    if fixing { review.undo(); showFix(); return }
    let was = review.screenId
    hand = .look
    review.undo()
    if review.screenId != was { scene?.setNeedsLayout() }
  }
  func redo() {
    hand = .look
    review.redo()
    if fixing { showFix() }
  }
  func act(_ a: Review.Message.Action) {
    review.hush()
    switch a {
    case .undo: undo()
    case .next: if let s = review.nextUnreviewed { go(to: s.id) }
    case .fixes: startFixes()
    }
  }

  // MARK: offline downloads and storage

  func syncReleasedSuppression() {
    guard let ws = review.ws else { return }
    let keys = desk.releasedMissingKeys(for: ws)
    if !keys.isEmpty { images.withhold(keys: keys) }
  }

  func draftVersionIds() -> Set<String> {
    guard let v = review.ws?.version.id, review.writing != nil else { return [] }
    return [v]
  }

  /// All note IDs with non-empty unsent reply drafts across every version on this Mac.
  func draftNoteIds() -> Set<String> {
    Set(review.replies.compactMap { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.key })
  }

  func openVersion(_ id: String) {
    playback.pause()
    if desk.reach == .live {
      desk.markTouched(versionId: id)
      images.allowAll()
    }
    review.open(version: id)
    syncReleasedSuppression()
  }

  /// Starts downloading missing captures for `ws` and returns the number of captures to download.
  @discardableResult
  func startDownload(_ ws: Workspace) -> Int {
    let missing = desk.files.missing(ws)
    var keys: Set<String> = []
    for c in ws.screens.flatMap(\.captures) where Remote.isMedia(c.media) {
      keys.insert(Files.key(c.media, nil))
      keys.insert(Files.key(c.media, Files.small))
    }
    images.allow(keys: keys)
    desk.files.download(ws)
    return missing.count
  }

  /// Brings back a single removed capture on demand when online.
  func downloadCapture(_ c: Capture) {
    if let v = review.ws?.version.id { desk.markTouched(versionId: v) }
    images.allow(keys: [Files.key(c.media, nil), Files.key(c.media, Files.small)])
    loaded = []
    videoFailed = false
    prepareVideo()
    scene?.setNeedsLayout()
  }

  private func flushBeforeRemoval(affectsCurrent: Bool) {
    review.finishWriting()
    review.save()
    if affectsCurrent {
      playback.pause()
      playback.clear()
      loaded = []
      videoFailed = false
    }
  }

  func removeDownload(_ item: Desk.Storage.VersionItem) async -> Desk.RemovalResult {
    flushBeforeRemoval(affectsCurrent: item.isCurrent)
    let res = await desk.removeDownload(
      macId: item.macId, versionId: item.versionId,
      keepWorkspace: item.hasDrafts, draftNoteIds: draftNoteIds())
    if !res.removedKeys.isEmpty {
      images.withhold(keys: res.removedKeys)
      scene?.invalidate(keys: res.removedKeys)
    }
    return res
  }

  func removeProjectDownloads(_ group: Desk.Storage.ProjectGroup) async -> Desk.RemovalResult {
    flushBeforeRemoval(affectsCurrent: group.versions.contains(where: \.isCurrent))
    let res = await desk.removeProjectDownloads(
      macId: group.macId, versionIds: group.versions.map(\.versionId),
      keepWorkspaces: draftVersionIds(), draftNoteIds: draftNoteIds())
    if !res.removedKeys.isEmpty {
      images.withhold(keys: res.removedKeys)
      scene?.invalidate(keys: res.removedKeys)
    }
    return res
  }

  func removeAllDownloads() async -> Desk.RemovalResult {
    flushBeforeRemoval(affectsCurrent: true)
    let res = await desk.removeAllDownloads(keepWorkspaces: draftVersionIds(), draftNoteIds: draftNoteIds())
    if !res.removedKeys.isEmpty {
      images.withhold(keys: res.removedKeys)
      scene?.invalidate(keys: res.removedKeys)
    }
    return res
  }
}
