import Foundation
import Testing

@testable import ReddleCore

/// What a workspace says, without ids and times that differ between the two sides.
private func gist(_ ws: Workspace) -> [String] {
  ws.screens.map { "\($0.title) \($0.verdict.rawValue)" }
    + ws.notes.sorted { $0.createdAt < $1.createdAt }.map { "\($0.target.rawValue) \($0.body) \($0.marks.count) \($0.status.rawValue) \($0.assignee) \($0.time ?? -1) \($0.until ?? -1) \($0.replies.map(\.body)) changed:\($0.isChanged)" }.sorted()
}

@Test func thePhoneShowsWhatTheMacWillDo() throws {
  let b = try Box(), s = b.store
  let (v, one) = try b.screen("One"), (_, two) = try b.screen("Two")
  let cap = try #require(try s.addCapture(one.id, file: b.png("a", gray: 0.8)))
  let fixed = try s.addNote(versionId: v.id, target: .screen, screenId: two.id, body: "Wrong colour")
  let other = try s.addNote(versionId: v.id, target: .version, body: "In general")
  try s.edit(fixed.id, ["status": "resolved", "assignee": "agent"])
  var phone = try s.workspace(v.id)
  let new = Change.newId()
  var list: [Change] = []
  func act(_ a: Change.Act, id: String = Change.newId()) { let c = Change(id: id, a); phone.apply(c); list.queue(c) }
  act(.add(note: .init(versionId: v.id, target: .screen, screenId: one.id, captureId: cap.id, marks: [.point(Pt(0.1, 0.2))])), id: new)
  for t in ["H", "He", "Hello"] { act(.text(note: new, body: t, was: "")) }
  #expect(list.count == 1)  // typing is part of the new note
  act(.marks(note: new, marks: [.point(Pt(0.1, 0.2)), .box(URect(x: 0, y: 0, w: 0.5, h: 0.5))], markedAt: nil))
  act(.reply(note: new, body: " And another thing "))
  act(.reopen(note: fixed.id, reply: "Not yet"))
  act(.text(note: other.id, body: "In general, fine", was: "In general"))
  act(.verdict(screen: two.id, verdict: .good, capture: nil))
  #expect(try s.perform(list).allSatisfy { $0.problem == nil })
  let mac = gist(try s.workspace(v.id)), mine = gist(phone)
  #expect(mine == mac)
  // The same again changes nothing.
  let before = try s.workspace(v.id)
  #expect(try s.perform(list).first?.note?.hasPrefix("n") == true)
  #expect(try s.workspace(v.id) == before)
  // Later changes know the note by its first id.
  list = []
  act(.remove(note: new, verdict: .unreviewed))
  _ = try s.perform(list)
  #expect(gist(phone) == gist(try s.workspace(v.id)))
  #expect(try s.workspace(v.id).notes.count == 2)
}

@Test func nobodysWordsAreLost() throws {
  let b = try Box(), s = b.store
  let v = try s.ensureVersion(try s.ensureProject("App"), "1"), n = try s.addNote(versionId: v.id, target: .version, body: "One")
  try s.setNote(n.id, body: "One, from the Mac")
  _ = try s.perform([Change(.text(note: n.id, body: "One, from the phone", was: "One"))])
  #expect(try s.getNote(n.id)?.body == "One, from the Mac\n\nOne, from the phone")
}

@Test func decisionsAreAboutWhatWasSeen() throws {
  let b = try Box(), s = b.store
  let (v, one) = try b.screen("One")
  let old = try #require(try s.addCapture(one.id, file: b.png("a", gray: 0.8))), n = try s.addNote(versionId: v.id, target: .screen, screenId: one.id, captureId: old.id, body: "Wrong")
  try s.edit(n.id, ["status": "resolved"])
  let new = try #require(try s.addCapture(one.id, file: b.png("b", gray: 0.3)))
  let out = try s.perform([Change(.verdict(screen: one.id, verdict: .good, capture: old.id)), Change(.accept(note: n.id, fix: "c99", reply: "")), Change(.verdict(screen: one.id, verdict: .good, capture: new.id))])
  #expect(out[0].problem?.contains("new capture") == true && out[1].problem?.contains("newer fix") == true && out[2].problem == nil)
  #expect(try s.getScreen(one.id)?.verdict == .good && s.getNote(n.id)?.status == .resolved)
}

@Test func aHandOffOnlyCountsOnceItWentSomewhere() throws {
  let b = try Box(), s = b.store
  let v = try s.ensureVersion(try s.ensureProject("App"), "1"), n = try s.addNote(versionId: v.id, target: .version, body: "One")
  let out = try s.createHandoff(versionId: v.id, noteIds: [n.id], scope: "All open notes", sent: false)
  #expect(try s.getNote(n.id)?.isChanged == true)
  #expect(try s.perform([Change(.sent(handoff: out.handoff.id, notes: [n.id], at: out.handoff.createdAt))]).first?.problem == nil)
  #expect(try s.getNote(n.id)?.isChanged == false)
}

@Test func wordsFromTwoSidesAreJoinedOnce() {
  func j(_ now: String, _ was: String, _ body: String) -> String { Change.join(now, was: was, body: body) }
  #expect(j("One", "One", "Two") == "Two")
  #expect(j("Theirs", "One", "Mine") == "Theirs\n\nMine")
  #expect(j("Theirs\n\nMine", "Mine", "Mine too") == "Theirs\n\nMine too")
  #expect(j("Theirs\n\nMine", "Mine", "") == "Theirs")
  #expect(j("Theirs\n\nMine", "Mine", "Their") == "Theirs")  // says it already
  #expect(j("One", "", "One and more") == "One and more")
  #expect(j("", "One", "Two") == "Two" && j("Same", "One", "Same") == "Same" && j("Theirs", "One", "") == "Theirs")
}

@Test func whatTheMacMayHaveIsNotChangedAnyMore() {
  let id = Change.newId()
  var l = [Change(id: id, .add(note: .init(versionId: "v1", target: .version, body: "A")))]
  l.queue(Change(.text(note: id, body: "AB", was: "A")), sent: 1)
  l.queue(Change(.text(note: id, body: "ABC", was: "AB")), sent: 1)
  #expect(l.map(\.act) == [.add(note: .init(versionId: "v1", target: .version, body: "A")), .text(note: id, body: "ABC", was: "A")])
  l.queue(Change(.marks(note: id, marks: [.point(Pt(0, 0))], markedAt: nil)), sent: 1)
  l.queue(Change(.marks(note: id, marks: [], markedAt: nil)), sent: 1)
  #expect(l.count == 3 && l.last?.act == .marks(note: id, marks: [], markedAt: nil))
}

@Test func numbersFarOutsideAreBroughtBack() throws {
  let m = try JSONDecoder().decode([Mark].self, from: Data(#"[{"type":"point","x":1e300,"y":-1e300},{"type":"pen","points":[[1e300,0.5]]},{"type":"box","x":0.1,"y":0.2,"w":0.3,"h":0.4}]"#.utf8))
  #expect(m == [.point(Pt(2, -1)), .pen([Pt(2, 0.5)]), .box(URect(x: 0.1, y: 0.2, w: 0.3, h: 0.4))])
  #expect(Store.timecode(1e300).hasSuffix(".00"))
}
