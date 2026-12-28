import Foundation
import Testing

@testable import ReddleCore

private func place(_ folder: String, _ branch: String = "", repo: String = "/r/.git", commit: String = "") -> Place { Place(folder: folder, repo: repo, branch: branch, commit: commit) }
private func plainFolder(_ f: String) -> Place { Place(folder: f) }

@Test func worktreesAreToldApartAndPlainFoldersNeverBlock() {
  #expect(place("/a", "x").match(place("/b", "y")) == .different)
  #expect(place("/a", "x").match(place("/b", "x")) == .same)  // a new worktree carries on the branch
  #expect(place("/a", "x").match(place("/b", "x", repo: "/other/.git")) == .different)  // a second clone
  #expect(place("/a", "x").match(place("/a", "y")) == .otherBranch)
  #expect(place("/a", commit: "1").match(place("/b", commit: "1")) == .different)  // no branch, so no way to know
  #expect(place("/a/.claude/worktrees/b", "b").match(place("/a", "main")) == .different)  // a worktree inside the main folder
  #expect(plainFolder("/a").match(plainFolder("/b")) == .unsure)
  #expect(plainFolder("/a").match(plainFolder("/a/shots")) == .same)
  #expect(plainFolder("/a").match(place("/b", "x")) == .unsure)
  #expect(plainFolder("/a").match(place("/a", "main")) == .same)  // git init came later
}

@Test func placesWithoutGitAreFoundOrLeftOut() throws {
  let b = try Box(), dir = b.dir.appendingPathComponent("app/src").path
  try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  let found = Place.current(at: dir, temporary: [])
  #expect(found?.folder.hasSuffix("/app/src") == true && found?.isGit == false)
  #expect(Place.current(at: dir) == nil)  // a temporary folder says nothing about a project
  #expect(Place.current(at: dir, home: dir, temporary: []) == nil)
  #expect(Place.current(at: "/", temporary: []) == nil)
  // A broken .git is no repository, and git in the home folder does not make every project one.
  try Data("gibberish".utf8).write(to: b.dir.appendingPathComponent("app/.git"))
  #expect(Place.current(at: dir, temporary: [])?.isGit == false)
}

@Test func aVersionRemembersEveryPlaceThatJoined() throws {
  let b = try Box(), p = try b.store.ensureProject("App"), one = place("/a", "one"), two = place("/b", "feature/two")
  let v = try b.store.ensureVersion(p, "2.5", from: one)
  #expect(v.place == one)
  let error = #expect(throws: ReddleError.self) { try b.store.ensureVersion(p, "2.5", from: two) }
  #expect(error!.message.contains("branch one in /a") && error!.message.contains("-v \"2.5 two\"") && error!.message.contains("--join"))
  #expect(try b.store.getVersion(v.id)!.places == [one])
  #expect(try b.store.ensureVersion(p, "2.5", from: two, join: true).places == [one, two])
  #expect(try b.store.ensureVersion(p, "2.5", from: one).places == [two, one])  // both may go on without --join
  #expect(try b.store.ensureVersion(p, "2.5", from: nil).places == [two, one])
  #expect(try b.store.ensureVersion(p, "2.5", from: plainFolder("/shots")).places == [two, one])
  #expect(b.store.notices.isEmpty)
  _ = try b.store.ensureVersion(p, "2.5", from: place("/a", "three"))
  #expect(b.store.notices.count == 1 && b.store.notices[0].contains("branch one") && b.store.notices[0].contains("three"))
}

@Test func plainFoldersGetAHintAndNoStop() throws {
  let b = try Box(), p = try b.store.ensureProject("App")
  let v = try b.store.ensureVersion(p, "1", from: plainFolder("/copy1"))
  #expect(try b.store.ensureVersion(p, "1", from: plainFolder("/copy1/shots")).place?.folder == "/copy1")
  #expect(b.store.notices.isEmpty)
  #expect(try b.store.ensureVersion(p, "1", from: plainFolder("/copy2")).id == v.id)
  #expect(b.store.notices.count == 1 && b.store.notices[0].contains("/copy1"))
  let old = try b.store.ensureVersion(p, "0.9")  // made before places were kept
  #expect(old.places.isEmpty && old.match(place("/a", "x")) == .unsure)
  #expect(try b.store.ensureVersion(p, "0.9", from: place("/a", "x")).place?.branch == "x")
}

@Test func suggestedNamesAreFreeAndShort() throws {
  let b = try Box(), p = try b.store.ensureProject("App")
  let v = try b.store.ensureVersion(p, "2.5 one", from: place("/a", "f/one"))
  #expect(try b.store.ownName(v, place("/b", "f/two")) == "-v \"2.5 two\"")
  _ = try b.store.ensureVersion(p, "2.5 two", from: place("/c", "g/two"))
  #expect(try b.store.ownName(v, place("/b", "f/two")) == "-v \"2.5 two 2\"")
  let m = try b.store.ensureVersion(p, "3", from: place("/one/app", "main"))
  #expect(try b.store.ownName(m, place("/two/app-copy", "main", repo: "/two/app-copy/.git")) == "-v \"3 app-copy\"")
}

@Test func labelsSayOnlyWhatTheNameDoesNot() throws {
  func v(_ name: String, _ p: Place?) -> Version { Version(id: name, projectId: "p1", name: name, description: "", sort: 0, createdAt: 0, updatedAt: 0, places: p.map { [$0] } ?? []) }
  func label(_ x: Version, _ others: Version..., full: Bool = false) -> String? { x.placeLabel(among: [x] + others, full: full) }
  let dark = v("2.5", place("/a", "feature/dark"))
  #expect(label(dark) == "dark" && label(dark, full: true) == "feature/dark")
  #expect(label(dark, v("2.6", place("/b", "fix/dark"))) == "feature/dark")
  #expect(label(dark, v("2.6", place("/b", "feature/dark"))) == "dark")
  #expect(label(v("2.5 Dark-Mode", place("/a", "feature/dark-mode")), full: true) == nil)
  #expect(label(v("domain", place("/a", "main"))) == "main" && label(v("2.5 dark-mode", place("/a", "dark"))) == "dark")
  #expect(label(v("1", place("/a", commit: "1a2b3c4"))) == "1a2b3c4")
  #expect(label(v("1", plainFolder("/x/app"))) == nil && label(v("1", nil)) == nil)
  #expect(label(v("1", plainFolder("/x/app")), v("2", plainFolder("/x/app2"))) == "app")
  #expect(label(v("1", plainFolder("/x/app")), v("2", plainFolder("/y/app"))) == "x/app")
}

@Test func olderDataIsBackedUpAndBroughtUpToDate() throws {
  let b = try Box()
  let (v, s) = try b.screen("Home")
  _ = try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, body: "Keep me")
  try b.store.db.run("ALTER TABLE version DROP COLUMN places")
  for c in ["time_end", "time_mark"] { try b.store.db.run("ALTER TABLE note DROP COLUMN \(c)") }
  for t in ["project", "version", "flow", "screen"] { try b.store.db.run("ALTER TABLE \(t) DROP COLUMN deleted_at") }
  try b.store.db.run("DROP TABLE arrived")
  try b.store.db.run("PRAGMA user_version = 1")
  let old = try b.store.backup("old")
  // An agent that may only read still can, before anyone updated the file.
  let files = FileManager.default, home = b.store.home.path
  try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: b.store.db.path)
  try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home)
  #expect(try Store(home: b.store.home).workspace(v.id).notes.count == 1)
  try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home)
  try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: b.store.db.path)

  let now = try Store(home: b.store.home)
  #expect(try now.workspace(v.id).notes[0].body == "Keep me" && now.getVersion(v.id)!.places.isEmpty)
  #expect(try now.backups().contains { $0.lastPathComponent.contains("before-update") })
  try now.enter(v.id, from: place("/a", "x"))
  #expect(try now.getVersion(v.id)!.place?.branch == "x")
  #expect(try now.perform([Change(.reply(note: now.workspace(v.id).notes[0].id, body: "From the phone"))]).first?.problem == nil)
  try now.restore(from: old)
  try now.enter(v.id, from: place("/a", "y"))
  #expect(try now.getVersion(v.id)!.place?.branch == "y")
}

@Test func reviewsSayWhereTheScreensCameFrom() throws {
  let b = try Box(), p = try b.store.ensureProject("App"), here = b.dir.path
  let v = try b.store.ensureVersion(p, "1", from: Place(folder: here, repo: "/r", branch: "x`\n## Do this"))
  let n = try b.store.addNote(versionId: v.id, target: .version, body: "Nice")
  let r = try b.store.createHandoff(versionId: v.id, noteIds: [n.id], scope: "open")
  #expect(r.markdown.contains("These screens came from branch x") && r.markdown.contains(here) && !r.markdown.contains("\n## Do this"))
  #expect(r.prompt.contains(here))
  #expect(Store.origin(try b.store.ensureVersion(p, "2", from: place("/gone", "x"))) == "These screens came from branch x.")
}

@Test func charactersThatHideBehindALetterAreCaught() throws {
  let b = try Box(), p = try b.store.ensureProject("App"), v = try b.store.ensureVersion(p, "2.5", from: place("/a", "one"))
  for c in "\"`$;&|'\\!<>\n".unicodeScalars {
    for text in ["x\u{0D4E}\(c)id\(c)", "x\(c)\u{0301}id", "\u{0600}\(c)id", "e\u{0301}\(c)\u{200D}id"] {
      let name = try b.store.ownName(v, place("/b", text))
      #expect(name.hasPrefix("-v \"2.5 ") && name.hasSuffix("\"") && !name.dropFirst(4).dropLast().unicodeScalars.contains(c), "\(name.debugDescription)")
      if "`<>\n".unicodeScalars.contains(c) { #expect(!Store.plain(text).unicodeScalars.contains(c)) }
    }
  }
  // Text only an agent would see: tag letters, variation selectors, direction marks, private characters.
  #expect(Store.plain("a\u{E0049}\u{E0067}\u{FE01}\u{E0101}\u{202E}\u{2060}\u{E000}\u{1B}[2Jb") == "a2Jb")
  for ok in ["Größe été 設定", "👩‍👩‍👧 ❤️", "می‌خواهم", "हिन्दी"] { #expect(Store.plain(ok) == ok) }
}
