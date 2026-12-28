import CoreGraphics
import Foundation
import Testing

@testable import ReddleCore

/// Every test gets its own folder, so they can all run at once.
final class Box {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reddle-test-\(UUID().uuidString)")
  let store: Store
  init() throws { store = try Store(home: dir.appendingPathComponent("home")) }
  deinit { try? FileManager.default.removeItem(at: dir) }

  func png(_ name: String, w: Int = 200, h: Int = 400, gray: CGFloat = 0.8) throws -> URL {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: gray, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let url = dir.appendingPathComponent(name)
    try Media.writePNG(ctx.makeImage()!, to: url)
    return url
  }

  func screen(_ title: String, version: Version? = nil) throws -> (Version, Screen) {
    let v = try version ?? store.ensureVersion(store.ensureProject("App"), "1.0")
    var s = Store.ScreenSpec()
    s.title = title
    return (v, try store.upsertScreen(v.id, s).screen)
  }
}

@Test func namesResolveToOneProjectAndVersion() throws {
  let b = try Box()
  let p = try b.store.ensureProject("My App")
  #expect(try b.store.ensureProject("my app").id == p.id)
  #expect(try b.store.findProject("my-app")?.id == p.id)
  let v = try b.store.ensureVersion(p, "2.0")
  #expect(try b.store.ensureVersion(p, "2.0").id == v.id)
  #expect(throws: ReddleError.self) { try b.store.ensureProject("!!!") }
}

@Test func newCaptureBecomesAfterAndAsksForReview() throws {
  let b = try Box()
  let (_, s) = try b.screen("Home")
  let one = try b.png("1.png"), two = try b.png("2.png", gray: 0.3)
  #expect(try b.store.addCapture(s.id, file: one) != nil)
  try b.store.setVerdict(s.id, .good)
  #expect(try b.store.addCapture(s.id, file: one) == nil, "the same file again is not a new capture")
  #expect(try b.store.getScreen(s.id)?.verdict == .good)
  try b.store.addCapture(s.id, file: two)
  let now = try b.store.getScreen(s.id)!
  #expect(now.captures.count == 2 && now.verdict == .unreviewed)
  #expect(now.previous?.sha != now.latest?.sha)
  #expect(now.latest?.width == 200 && now.latest?.height == 400)
}

@Test func changedMeansTheReviewerTouchedItSinceTheLastHandoff() throws {
  let b = try Box()
  let (v, s) = try b.screen("Home")
  let c = try b.store.addCapture(s.id, file: b.png("1.png"))!
  let n = try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, captureId: c.id, body: "Fix", marks: [.point(Pt(0.5, 0.5))])
  #expect(n.isChanged)
  let r = try b.store.createHandoff(versionId: v.id, noteIds: [n.id], scope: "open")
  #expect(try b.store.getNote(n.id)?.isChanged == false)
  #expect(r.markdown.contains("### \(n.id)") && r.prompt.contains(r.reviewFile.path))
  #expect(FileManager.default.fileExists(atPath: r.handoff.dir + "/images/\(n.id).png"))
  usleep(3000)
  try b.store.claim(n.id, by: "Codex")
  #expect(try b.store.getNote(n.id)?.isChanged == false, "agent work is not a reviewer change")
  try b.store.setNote(n.id, body: "Fix this too")
  #expect(try b.store.getNote(n.id)?.isChanged == true)
}

@Test func resolveAcceptReopen() throws {
  let b = try Box()
  let (v, s) = try b.screen("Home")
  let c = try b.store.addCapture(s.id, file: b.png("1.png"))!
  let n = try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, captureId: c.id, body: "Fix")
  try b.store.claim(n.id, by: "Codex")
  #expect(throws: ReddleError.self) { try b.store.claim(n.id, by: "Claude") }
  try b.store.resolve(n.id, by: "Codex", message: "Done", after: b.png("2.png", gray: 0.1))
  var now = try b.store.getNote(n.id)!
  #expect(now.status == .resolved && now.replies.map(\.body) == ["Done"] && now.fixCaptureId != nil && now.fixCaptureId != c.id)
  try b.store.reopen(n.id, reply: "Not quite")
  now = try b.store.getNote(n.id)!
  #expect(now.status == .open && now.isChanged && now.assignee.isEmpty && now.replies.last?.author == "reviewer")
  try b.store.accept(n.id)
  #expect(throws: ReddleError.self) { try b.store.resolve(n.id, by: "Codex", message: "again") }
}

@Test func failedResolveChangesNothing() throws {
  let b = try Box()
  let (v, s) = try b.screen("Home")
  let n = try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, body: "Fix")
  #expect(throws: ReddleError.self) { try b.store.resolve(n.id, by: "Codex", message: "Done", after: URL(fileURLWithPath: "/nope.png")) }
  let now = try b.store.getNote(n.id)!
  #expect(now.status == .open && now.replies.isEmpty)
}

@Test func importIsRepeatableAndAllOrNothing() throws {
  let b = try Box()
  _ = try b.png("a.png")
  let json = """
    {"project":"App","version":"1","flows":[{"name":"Start","chain":true,"screens":[
      {"key":"a","title":"A","capture":"a.png"},{"key":"b","kind":"step","title":"B"},{"key":"c","title":"C","capture":"a.png","links":[{"to":"a","label":"back"}]}]}]}
    """
  let m = try JSONDecoder().decode(Manifest.self, from: Data(json.utf8))
  let first = try b.store.importManifest(m, base: b.dir, author: "t")
  #expect(first.screensAdded == 3 && first.capturesAdded == 2 && first.links == 3)
  let again = try b.store.importManifest(m, base: b.dir, author: "t")
  #expect(again.screensAdded == 0 && again.capturesAdded == 0 && again.capturesUnchanged == 2)
  let ws = try b.store.workspace(first.versionId)
  #expect(ws.screens.map(\.key) == ["a", "b", "c"] && ws.links.count == 3)
  let bad = try JSONDecoder().decode(Manifest.self, from: Data(#"{"project":"Other","version":"1","screens":[{"title":"X","links":["ghost"]}]}"#.utf8))
  #expect(throws: ReddleError.self) { try b.store.importManifest(bad, base: b.dir, author: "t") }
  #expect(try b.store.findProject("Other") == nil)
}

@Test func moveReordersAcrossFlows() throws {
  let b = try Box()
  let v = try b.screen("One").0
  let ids = try ["One", "Two", "Three"].map { try b.screen($0, version: v).1.id }
  try b.store.moveScreens([ids[2]], before: ids[0])
  #expect(try b.store.workspace(v.id).screens.map(\.title) == ["Three", "One", "Two"])
  let f = try b.store.ensureFlow(v.id, "Late")
  try b.store.moveScreens([ids[1]], toFlow: .some(f.id))
  #expect(try b.store.workspace(v.id).screens.first?.title == "Two", "screens in a flow come before loose ones")
}

@Test func archivingHidesNotesOnTheScreenAndRestoreBringsThemBack() throws {
  let b = try Box()
  let (v, s) = try b.screen("Home")
  try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, body: "Fix")
  try b.store.setArchived(s.id, true)
  #expect(try b.store.workspace(v.id).notes.isEmpty)
  #expect(try b.store.library()[0].versions[0].open == 0)
  try b.store.setArchived(s.id, false)
  #expect(try b.store.workspace(v.id).notes.count == 1)
}

@Test func tidyKeepsWhatStillNeedsWork() throws {
  let b = try Box()
  let (v, done) = try b.screen("Done")
  let busy = try b.screen("Busy", version: v).1
  let n1 = try b.store.addNote(versionId: v.id, target: .screen, screenId: done.id, body: "x")
  try b.store.accept(n1.id)
  try b.store.addNote(versionId: v.id, target: .screen, screenId: busy.id, body: "y")
  for s in [done, busy] { try b.store.setVerdict(s.id, .good) }
  #expect(try b.store.tidy(versionIds: [v.id], screens: true, dryRun: true).screens == [done.id])
  #expect(try b.store.workspace(v.id).screens.count == 2)
  _ = try b.store.tidy(versionIds: [v.id], screens: true)
  #expect(try b.store.workspace(v.id).screens.map(\.id) == [busy.id])
}

@Test func copiedVersionStartsWithOldCapturesAsBefore() throws {
  let b = try Box()
  let (v, s) = try b.screen("Home")
  let t = try b.screen("Next", version: v).1
  try b.store.addCapture(s.id, file: b.png("1.png"))
  try b.store.addLink(v.id, from: s.id, to: t.id, label: "go")
  try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, body: "old note")
  let p = try b.store.getProject(v.projectId)!
  let ws = try b.store.workspace(b.store.copyVersion(v.id, as: "2.0", in: p).id)
  #expect(ws.screens.count == 2 && ws.links.first?.label == "go" && ws.notes.isEmpty)
  #expect(ws.screens[0].latest?.label == "1.0")
}

@Test func backupRestoresWhileTheDatabaseIsOpen() throws {
  let b = try Box()
  let (v, s) = try b.screen("Home")
  let saved = try b.store.backup()
  try b.store.remove(s.id)
  #expect(try b.store.workspace(v.id).screens.isEmpty)
  try b.store.db.restore(from: saved.path)
  #expect(try b.store.workspace(v.id).screens.count == 1)
}

@Test func anotherConnectionNoticesWrites() throws {
  let b = try Box()
  let other = try Store(home: b.store.home)
  let before = other.db.dataVersion
  try b.store.ensureProject("New")
  #expect(other.db.dataVersion != before)
  let mine = b.store.db.dataVersion
  try b.store.ensureProject("Newer")
  #expect(b.store.db.dataVersion == mine, "own writes do not count")
}

@Test func editRejectsUnknownFieldsAndBadValues() throws {
  let b = try Box()
  let (_, s) = try b.screen("Home")
  #expect(throws: ReddleError.self) { try b.store.edit(s.id, ["titel": "x"]) }
  #expect(throws: ReddleError.self) { try b.store.edit(s.id, ["title": "New", "verdict": "fine"]) }
  #expect(try b.store.getScreen(s.id)?.title == "Home", "one bad field rolls back the rest")
  #expect(throws: ReddleError.self) { try b.store.edit("s999", ["title": "x"]) }
}

@Test func marksSurviveJSON() throws {
  let marks: [Mark] = [
    .point(Pt(0.1, 0.2)), .box(URect(x: 0.1, y: 0.2, w: 0.3, h: 0.4)), .ellipse(URect(x: 0, y: 0, w: 1, h: 1)),
    .arrow(from: Pt(0, 0), to: Pt(0.5, 0.5)), .pen([Pt(0, 0), Pt(0.1, 0.1), Pt(0.2, 0)]),
  ]
  #expect(try JSONDecoder().decode([Mark].self, from: JSONEncoder().encode(marks)) == marks)
  #expect(marks[4].bounds == URect(x: 0, y: 0, w: 0.2, h: 0.1))
}

@Test func locationNamesTheElementUnderTheMark() throws {
  let b = try Box()
  let (v, s) = try b.screen("Home")
  let els = [Element(label: "Pay", source: "Pay.tsx:9", x: 0.1, y: 0.8, w: 0.8, h: 0.1), Element(label: "Title", x: 0.1, y: 0.1, w: 0.8, h: 0.1)]
  let c = try b.store.addCapture(s.id, file: b.png("1.png"), elements: els)!
  let n = try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, captureId: c.id, marks: [.arrow(from: Pt(0.2, 0.15), to: Pt(0.5, 0.85))])
  let loc = b.store.locate(n, on: c, readText: false)
  #expect(loc.elements.map(\.label) == ["Pay"], "an arrow is about its tip, not its tail")
  #expect(loc.marks == ["arrow pointing at x 100, y 340 (bottom center)"])
}
