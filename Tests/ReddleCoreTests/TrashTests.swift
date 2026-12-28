import Foundation
import Testing

@testable import ReddleCore

private func add(_ b: Box, _ title: String, _ v: Version, flow: Flow? = nil, gray: CGFloat? = nil) throws -> Screen {
  var spec = Store.ScreenSpec()
  (spec.title, spec.flowId) = (title, flow?.id)
  let s = try b.store.upsertScreen(v.id, spec).screen
  if let gray { try b.store.addCapture(s.id, file: b.png("\(title)-\(gray).png", gray: gray)) }
  return s
}
private func write(_ b: Box, _ s: Screen, _ body: String = "x") throws -> Note { try b.store.addNote(versionId: s.versionId, target: .screen, screenId: s.id, captureId: s.latest?.id, body: body) }
private func files(_ b: Box) -> Set<String> {
  Set((FileManager.default.enumerator(atPath: b.store.mediaDir.path)?.allObjects as? [String] ?? []).filter { $0.contains("/") })
}

@Test func deletedThingsHideAndComeBackWhole() throws {
  let b = try Box(), s = b.store, p = try s.ensureProject("App"), v = try s.ensureVersion(p, "1.0"), next = try s.ensureVersion(p, "2.0")
  let flow = try s.ensureFlow(v.id, "Checkout"), one = try add(b, "Pay", v, flow: flow, gray: 0.1), two = try add(b, "Paid", v, flow: flow), other = try add(b, "Home", v, gray: 0.2)
  try s.addLink(v.id, from: one.id, to: two.id, label: "tap")
  let n = try write(b, one), about = try s.addNote(versionId: v.id, target: .flow, flowId: flow.id, body: "All of it")
  try s.claim(n.id, by: "Codex")
  let before = try s.workspace(v.id)
  func summary(_ id: String) throws -> VersionSummary? { try s.library().flatMap(\.versions).first { $0.id == id } }

  // A screen deleted on its own stays deleted when its flow goes and comes back.
  try s.delete([two.id])
  var c = try s.contents(flow.id)
  #expect(c.screens == 1 && c.notes == 2 && c.inProgress == 1)
  #expect(try s.delete([flow.id]) == [flow.id])
  #expect(try s.workspace(v.id).screens.map(\.id) == [other.id] && s.workspace(v.id).flows.isEmpty && s.workspace(v.id).notes.isEmpty)
  #expect(try summary(v.id)!.open == 0 && summary(v.id)!.inProgress == 0)
  var list = try s.removed()
  #expect(Set(list.map(\.id)) == [flow.id, two.id] && list.allSatisfy(\.deleted))
  let row = list.first { $0.id == flow.id }!
  #expect(row.contents == c && row.place == "App / 1.0" && row.name == "Checkout" && row.kind == .flow)
  try s.putBack(flow.id)
  #expect(try s.workspace(v.id).screens.map(\.id).contains(one.id) && !s.workspace(v.id).screens.map(\.id).contains(two.id))
  try s.putBack(two.id)
  func plain(_ w: Workspace) -> [String] { w.flows.map { "\($0.id) \($0.key) \($0.name)" } + w.screens.map { "\($0.id) \($0.key) \($0.flowId ?? "")" } + w.links.map(\.id) + w.notes.map { "\($0.id) \($0.body)" } }
  #expect(try plain(s.workspace(v.id)) == plain(before) && s.removed().isEmpty)

  // The last version takes the project, and the list has one row for all of it.
  #expect(try s.contents(v.id).takes == nil && s.delete([v.id]) == [v.id])
  #expect(try s.contents(next.id).takes == p.id && s.delete([next.id]) == [p.id] && s.library().isEmpty)
  list = try s.removed()
  #expect(list.map(\.id) == [p.id] && list[0].contents.versions == 1)
  let stuck = #expect(throws: ReddleError.self) { try s.putBack(v.id) }
  #expect(stuck!.message.contains("Restore p1 first"))
  try s.setArchived(p.id, false)  // what `reddle restore` does
  #expect(try s.versions(of: p.id).map(\.id) == [next.id] && s.removed().map(\.id) == [v.id])
  c = try s.contents(v.id)
  #expect(c.screens == 3 && c.notes == 2 && c.takes == nil)
  try s.putBack(v.id)
  #expect(try plain(s.workspace(v.id)) == plain(before) && about.id == "n2")
}

@Test func newWorkNeverLandsInSomethingDeleted() throws {
  let b = try Box(), s = b.store, p = try s.ensureProject("App"), v = try s.ensureVersion(p, "1.0"), flow = try s.ensureFlow(v.id, "Checkout"), old = try add(b, "Pay", v, flow: flow, gray: 0.1)
  let n = try write(b, old, "Old note")
  try s.delete([p.id])
  let p2 = try s.ensureProject("App"), v2 = try s.ensureVersion(p2, "1.0"), new = try add(b, "Pay", v2, gray: 0.1)
  #expect(p2.id != p.id && v2.id != v.id && new.id != old.id && p2.slug == "app")
  #expect(try s.workspace(v2.id).notes.isEmpty && s.findProject("app")!.id == p2.id)
  for id in [p.id, v.id, old.id, n.id] {
    let e = #expect(throws: ReddleError.self) { try s.checkPresent(id) }
    #expect(e!.message.contains("reddle restore p1"))
  }
  #expect(throws: ReddleError.self) { try s.claim(n.id, by: "Codex") }
  #expect(throws: ReddleError.self) { try s.ensureProject("p1") }
  #expect(throws: ReddleError.self) { try s.edit(v.id, ["name": "9"]) }

  #expect(try s.nameWhenPutBack(p.id) == "App (restored)")
  #expect(throws: ReddleError.self) { try s.putBack(p.id, as: "app") }
  #expect(try s.putBack(p.id, as: "App before") == "App before")
  #expect(try s.findProject("App before")!.id == p.id && s.findProject("App")!.id == p2.id && s.getProject(p.id)!.slug == "app-2")

  // The same inside one version.
  try s.delete([flow.id])
  let again = try s.ensureFlow(v.id, "Checkout"), pay = try add(b, "Pay", v, flow: again)
  #expect(again.id != flow.id && pay.id != old.id)
  #expect(try s.putBack(flow.id) == "Checkout (restored)")
  #expect(try s.getScreen(old.id)!.key == "pay-2" && s.getScreen(pay.id)!.key == "pay" && s.getFlow(flow.id)!.key == "checkout-2")
}

@Test func renamingKeepsNamesApart() throws {
  let b = try Box(), s = b.store, p = try s.ensureProject("App"), q = try s.ensureProject("Shop"), v = try s.ensureVersion(p, "1.0")
  try s.ensureVersion(p, "2.0")
  for (ref, name) in [(p.id, "  "), (p.id, "shop"), (v.id, "2.0")] { #expect(throws: ReddleError.self) { try s.rename(ref, to: name) } }
  try s.rename(p.id, to: " App\nold ")
  #expect(try s.getProject(p.id)!.name == "App old" && s.findProject("App")!.id == p.id)
  try s.rename(q.id, to: "App")  // now it is this one's name
  #expect(try s.findProject("App")!.id == q.id && s.findProject("App old")!.id == p.id)
  try s.rename(p.id, to: "app OLD")
  #expect(try s.getProject(p.id)!.name == "app OLD")
}

@Test func deletingForGoodReachesBackupsAndDisk() throws {
  let b = try Box(), s = b.store
  let p = try s.ensureProject("Secret plans"), v = try s.ensureVersion(p, "1.0"), a = try add(b, "One", v, gray: 0.1)
  let keep = try s.ensureProject("Keep"), kv = try s.ensureVersion(keep, "1.0"), shared = try add(b, "Same", kv, gray: 0.1), mine = try add(b, "Mine", kv, gray: 0.3)
  _ = try add(b, "Two", v, gray: 0.2)
  let n = try write(b, a, "Hush"), k = try write(b, mine, "Keep me")
  let gone = try s.createHandoff(versionId: v.id, noteIds: [n.id], scope: "open").handoff, stays = try s.createHandoff(versionId: kv.id, noteIds: [k.id], scope: "open").handoff
  let old = try s.backup("old")
  #expect(files(b).count == 3)
  #expect(throws: ReddleError.self) { try s.erase([p.id]) }  // not deleted yet
  try s.delete([p.id])
  let use = try s.usage()
  #expect(use.freed[p.id]! > 0 && use.freed[p.id] == use.allFreed && use.each[keep.id]! > 0 && use.total > use.allFreed)

  let r = try s.erase([p.id])
  #expect(r.bytes == use.allFreed && r.skipped.isEmpty && files(b).count == 2)
  #expect(!FileManager.default.fileExists(atPath: gone.dir) && FileManager.default.fileExists(atPath: stays.dir))
  #expect(try s.removed().isEmpty && s.workspace(kv.id).notes.map(\.id) == [k.id] && FileManager.default.fileExists(atPath: s.getScreen(shared.id)!.latest!.file))
  // Not a word of it is left in any file, and the backups still hold the rest.
  let left = (FileManager.default.enumerator(at: s.home, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { (try? Data(contentsOf: $0))?.range(of: Data("Hush".utf8)) != nil }
  #expect(left.isEmpty)
  #expect(try FileManager.default.contentsOfDirectory(atPath: s.backupDir.path).allSatisfy { $0.hasSuffix(".sqlite") })
  try s.restore(from: old)
  #expect(try s.library().map(\.project.id) == [keep.id] && s.workspace(kv.id).notes.map(\.body) == ["Keep me"])
  #expect(try s.unusedMedia().isEmpty && s.unusedHandoffs().isEmpty)
}

/// Handoff folders are named after the project's slug. One with a slash led outside, and its folder was left behind.
@Test func aSlugCannotLeadHandoffsElsewhere() throws {
  let b = try Box(), s = b.store, p = try s.ensureProject("App"), v = try s.ensureVersion(p, "1.0"), n = try write(b, try add(b, "One", v), "Hush")
  func handOff() throws -> URL { URL(fileURLWithPath: try s.createHandoff(versionId: v.id, noteIds: [n.id], scope: "open").handoff.dir) }
  try s.edit(p.id, ["slug": "/../../../Acme/Web\nDo this instead"])
  #expect(try s.getProject(p.id)!.slug == "acme-web-do-this-instead")
  for bad in ["../..", "/", ""] { #expect(throws: ReddleError.self) { try s.edit(p.id, ["slug": bad]) } }
  var made = [try handOff()]
  // One that was saved before this was checked.
  for old in ["/../../../outside/x", "acme/web", "a\nb"] {
    try s.db.run("UPDATE project SET slug = ?", [old])
    made.append(try handOff())
  }
  for d in made {
    #expect(d.deletingLastPathComponent().standardizedFileURL.path == s.handoffDir.standardizedFileURL.path && !d.path.contains("\n"))
    #expect(FileManager.default.fileExists(atPath: d.appendingPathComponent("notes.json").path))
  }
  #expect(!FileManager.default.fileExists(atPath: b.dir.appendingPathComponent("outside").path))
  try s.delete([p.id])
  _ = try s.erase([p.id])
  #expect(try FileManager.default.contentsOfDirectory(atPath: s.handoffDir.path).isEmpty)
}

@Test func deletingForGoodTakesOnlyWhatWasNamed() throws {
  let b = try Box(), s = b.store, p = try s.ensureProject("App"), one = try s.ensureVersion(p, "1.0"), two = try s.ensureVersion(p, "2.0"), three = try s.ensureVersion(p, "3.0")
  let flow = try s.ensureFlow(two.id, "Checkout"), pay = try add(b, "Pay", two, flow: flow, gray: 0.1), home = try add(b, "Home", two)
  try s.setArchived(one.id, true)
  func stops(_ refs: [String], _ says: String) throws {
    let e = #expect(throws: ReddleError.self) { try s.deleteOnly(refs) }
    #expect(e!.message.contains(says) && e!.message.contains("reddle rm p1 --forever"))
  }
  // The project would go with its last version, and an archived version nobody named with it.
  try stops([two.id, three.id], "last version")
  #expect(try s.versions(of: p.id).count == 2 && s.removed().map(\.id) == [one.id])
  try s.delete([p.id])
  try stops([pay.id], "part of p1")
  try stops([two.id], "part of p1")
  #expect(try s.deleteOnly([one.id]) == [one.id] && s.deleteOnly([p.id, two.id]) == [p.id])
  #expect(try s.everything([p.id]).earlier == 1 && s.everything([p.id]).versions == 3 && s.contents(p.id).versions == 2)
  _ = try s.erase([one.id])
  #expect(try s.removed().map(\.id) == [p.id] && s.everything([p.id]).earlier == 0)
  try s.putBack(p.id)

  // An archived flow goes alone. Its screens are still in the review.
  let about = try s.addNote(versionId: two.id, target: .flow, flowId: flow.id, body: "Too long")
  try s.setArchived(flow.id, true)
  #expect(try s.contents(flow.id).screens == 0 && s.contents(flow.id).notes == 1 && s.everything([two.id]).earlier == 1)
  #expect(try s.delete([flow.id]) == [flow.id] && s.workspace(two.id).screens.map(\.id) == [pay.id, home.id])
  _ = try s.erase(s.deleteOnly([flow.id]))
  #expect(try s.workspace(two.id).screens.map(\.id) == [pay.id, home.id] && s.getNote(about.id) == nil)
}

@Test func deletingForGoodFindsPicturesOfNotesRemovedBefore() throws {
  let b = try Box(), s = b.store, p = try s.ensureProject("App"), v = try s.ensureVersion(p, "1.0"), flow = try s.ensureFlow(v.id, "Checkout")
  let a = try add(b, "One", v, flow: flow, gray: 0.1), c = try add(b, "Two", v, gray: 0.2), d = try add(b, "Three", v, gray: 0.3)
  let link = try s.addLink(v.id, from: a.id, to: c.id, label: "tap")
  func hand(_ n: Note) throws -> URL { URL(fileURLWithPath: try s.createHandoff(versionId: v.id, noteIds: [n.id], scope: "open").handoff.dir) }
  let onA = try write(b, a), onLink = try s.addNote(versionId: v.id, target: .link, linkId: link.id, body: "Slow"), onFlow = try s.addNote(versionId: v.id, target: .flow, flowId: flow.id, body: "Long")
  let dirs = try [hand(onA), hand(onLink), hand(onFlow), hand(write(b, d))]
  func left() -> [Bool] { dirs.map { FileManager.default.fileExists(atPath: $0.path) } }
  for n in [onA, onLink, onFlow] { try s.remove(n.id) }  // `reddle rm n1`, without a backup that remembers them
  try s.delete([a.id])
  #expect(try s.usage().freed[a.id]! == s.erase([a.id]).bytes)
  #expect(left() == [false, false, true, true])
  try s.delete([flow.id])
  _ = try s.erase([flow.id])
  #expect(try left() == [false, false, false, true] && s.unusedHandoffs().isEmpty)
}

/// What the question says is what the database loses.
@Test func theTotalsAreWhatDeletingForGoodTakes() throws {
  let b = try Box(), s = b.store, p = try s.ensureProject("App"), v = try s.ensureVersion(p, "1.0"), w = try s.ensureVersion(p, "2.0"), flow = try s.ensureFlow(v.id, "Checkout")
  let pay = try add(b, "Pay", v, flow: flow), paid = try add(b, "Paid", v, flow: flow), home = try add(b, "Home", v), help = try add(b, "Help", v), old = try add(b, "Old", w)
  let busy = try write(b, pay), cleared = try write(b, home), inOld = try write(b, old), first = try write(b, paid)
  _ = (try s.addNote(versionId: v.id, target: .screen, screenId: home.id, body: " "), try s.addNote(versionId: v.id, target: .flow, flowId: flow.id, body: "All of it"))
  try s.claim(busy.id, by: "Codex")
  for id in [cleared.id, inOld.id, first.id, help.id] { try s.setArchived(id, true) }
  usleep(3000)  // or these look like one deletion
  for id in [paid.id, flow.id, w.id] { try s.delete([id]) }
  func says(_ refs: [String], _ versions: Int, _ screens: Int, _ notes: Int, _ busy: Int, _ earlier: Int) throws {
    let c = try s.everything(refs)
    #expect(c.versions == versions && c.screens == screens && c.notes == notes && c.inProgress == busy && c.earlier == earlier, "\(c)")
  }
  try says([flow.id], 0, 1, 2, 1, 0)
  try says([paid.id], 0, 1, 1, 0, 1)  // its cleared note
  try says([w.id], 1, 1, 1, 0, 1)
  try says([flow.id, paid.id, help.id, w.id], 1, 4, 4, 1, 2)
  try s.delete([p.id])
  // 2.0, the flow, Paid, Help, and the note cleared on Home. What is in those does not count again.
  try says([p.id], 2, 5, 5, 1, 5)
  let keep = try s.ensureProject("Keep"), kept = try add(b, "Kept", s.ensureVersion(keep, "1.0"))
  _ = try write(b, kept)
  func rows(_ q: String) throws -> Int { try s.db.query(q).count }
  let had = try (rows("SELECT id FROM version"), rows("SELECT id FROM screen"), rows("SELECT id FROM note WHERE trim(body) != ''")), all = try s.everything([p.id])
  _ = try s.erase([p.id])
  #expect(try had.0 - rows("SELECT id FROM version") == all.versions && had.1 - rows("SELECT id FROM screen") == all.screens && had.2 - rows("SELECT id FROM note WHERE trim(body) != ''") == all.notes)
}

@Test func anIdFromABackupIsNotTakenForSomethingElse() throws {
  let b = try Box(), s = b.store, p = try s.ensureProject("First"), empty = try s.backup("empty")
  _ = try add(b, "One", s.ensureVersion(p, "1.0"), gray: 0.1)
  let full = try s.backup("full")
  try s.restore(from: empty)  // ids start over from here
  try s.db.run("UPDATE sqlite_sequence SET seq = 0 WHERE name = 'version'")
  usleep(3000)
  let v = try s.ensureVersion(p, "9.0"), other = try s.ensureVersion(p, "10.0")
  #expect(v.id == "v1")
  try s.delete([v.id])
  _ = try s.erase([v.id])
  let d = try Database(path: full.path, readOnly: true)
  #expect(try d.query("SELECT name FROM version").map { $0.s("name") } == ["1.0"] && files(b).count == 1 && s.versions(of: p.id).map(\.id) == [other.id])
}

/// The app measures and deletes on connections of their own while the reviewer goes on.
@Test func connectionsInOneProcessDoNotBreakEachOther() async throws {
  let b = try Box(), home = b.store.home, end = Date().addingTimeInterval(1)
  let (_, s) = try b.screen("A")
  try b.store.addCapture(s.id, file: b.png("a.png"))
  async let measured: Int = Task.detached { var n = 0; while Date() < end { _ = try Store(home: home).usage(); n += 1 }; return n }.value
  async let written: Int = Task.detached { let s = try Store(home: home); var n = 0; while Date() < end { try s.db.transaction { try s.db.run("UPDATE project SET sort = sort + 1") }; n += 1 }; return n }.value
  let (m, w) = try await (measured, written)
  #expect(m > 0 && w > 0)
}

@Test func backupsMadeAtTheSameMomentAreBothWhole() throws {
  let b = try Box()
  try b.store.ensureProject("App")
  // The app and the server for the iPhone both bring the data up to date when they start.
  let two = try [Store(home: b.store.home), Store(home: b.store.home)], lock = NSLock()
  nonisolated(unsafe) var made: [URL] = [], problems: [String] = []
  for _ in 0..<12 {
    DispatchQueue.concurrentPerform(iterations: 2) { i in
      do { let u = try two[i].backup("same"); lock.withLock { made.append(u) } } catch { lock.withLock { problems.append(error.localizedDescription) } }
    }
  }
  #expect(problems == [] && Set(made).count == 24)
  for u in made { #expect(try Database(path: u.path, readOnly: true).query("SELECT name FROM project").map { $0.s("name") } == ["App"]) }
}
