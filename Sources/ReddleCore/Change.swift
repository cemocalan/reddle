import Foundation

// What the reviewer does on the phone travels as a list of changes. The phone shows each one at once with `apply`,
// keeps it until the Mac has it, and the Mac does the same thing to the real data with `perform`.

/// One thing the reviewer did away from the Mac.
public struct Change: Codable, Identifiable, Equatable, Sendable {
  /// Made up where it happened, so one that is sent twice is done once. A new note is known by this id until the Mac gives it a number.
  public var id: String
  public var act: Act

  public enum Act: Codable, Equatable, Sendable {
    case add(note: Draft)
    /// `was` is the text it replaces. When the Mac has other text by now, both are kept.
    case text(note: String, body: String, was: String)
    case marks(note: String, marks: [Mark], markedAt: Double?)
    case span(note: String, from: Double?, to: Double?)
    case reply(note: String, body: String)
    /// `fix` is the capture that was judged. A newer one has to be looked at first.
    case accept(note: String, fix: String?, reply: String)
    case reopen(note: String, reply: String)
    /// Takes an accept or reopen back.
    case status(note: String, status: NoteStatus, assignee: String)
    case remove(note: String, verdict: Verdict?)
    case restore(note: String, verdict: Verdict?)
    /// `capture` is the one that was judged.
    case verdict(screen: String, verdict: Verdict, capture: String?)
    /// The words from the Mac were copied or shared. `at` is when they were written.
    case sent(handoff: String, notes: [String], at: Int64)

    /// The note this is about, when there already is one.
    public var note: String? {
      switch self {
      case .text(let n, _, _), .marks(let n, _, _), .span(let n, _, _), .reply(let n, _), .accept(let n, _, _), .reopen(let n, _), .status(let n, _, _), .remove(let n, _), .restore(let n, _): n
      case .add, .verdict, .sent: nil
      }
    }
  }

  /// A note that has something in it from the start.
  public struct Draft: Codable, Equatable, Sendable {
    public var versionId: String
    public var target: NoteTarget
    public var screenId, flowId, linkId, captureId: String?
    public var body: String
    public var marks: [Mark]
    public var time, until, markedAt: Double?
    public init(
      versionId: String, target: NoteTarget, screenId: String? = nil, flowId: String? = nil, linkId: String? = nil, captureId: String? = nil, body: String = "",
      marks: [Mark] = [], time: Double? = nil, until: Double? = nil, markedAt: Double? = nil
    ) {
      (self.versionId, self.target, self.screenId, self.flowId, self.linkId, self.captureId) = (versionId, target, screenId, flowId, linkId, captureId)
      (self.body, self.marks, self.time, self.until, self.markedAt) = (body, marks, time, Store.end(time, until), markedAt)
    }
    public func note(id: String, now: Int64 = 0) -> Note {
      Note(
        id: id, versionId: versionId, target: target, screenId: screenId, flowId: flowId, linkId: linkId, captureId: captureId, fixCaptureId: nil, body: body, marks: marks, time: time, until: until,
        markedAt: markedAt, status: .open, author: "reviewer", assignee: "", createdAt: now, updatedAt: now, reviewerAt: now, handedOffAt: nil, archivedAt: nil, replies: [])
    }
  }

  public init(id: String = Change.newId(), _ act: Act) { (self.id, self.act) = (id, act) }
  /// Starts with an x, which no stored record does.
  public static func newId() -> String { "x" + UUID().uuidString.lowercased().filter { $0 != "-" } }
  public static func isNew(_ noteId: String) -> Bool { noteId.hasPrefix("x") }

  /// The note this is about.
  public var note: String? { if case .add = act { id } else { act.note } }

  /// What became of a change on the Mac.
  public struct Outcome: Codable, Equatable, Sendable {
    public var id: String
    /// The number the Mac gave a new note.
    public var note: String?
    /// Why it was not done. It will not be done later either, so the phone lets go of it and tells the reviewer.
    public var problem: String?
    public init(id: String, note: String? = nil, problem: String? = nil) { (self.id, self.note, self.problem) = (id, note, problem) }
  }
}

extension Change {
  /// The words of a note that says `now`, after someone changed `was` into `body` somewhere else. Nobody's words are lost.
  public static func join(_ now: String, was: String, body: String) -> String {
    if now == was || now.isEmpty || body.contains(now) { return body }
    // Joined before. Only the part that belongs to this side changes.
    let others = !was.isEmpty && now.hasSuffix("\n\n" + was) ? String(now.dropLast(was.count + 2)) : now
    return body.isEmpty || others.contains(body) ? others : others + "\n\n" + body
  }
}

extension Array where Element == Change {
  /// Adds a change. Typing goes into the text change that is still waiting, so a paragraph is not a hundred changes. Drawing does the same, as every stroke brings all the others along.
  /// The Mac may have the first `sent` changes already, so they stay as they are.
  public mutating func queue(_ c: Change, sent: Int = 0) {
    guard let n = c.act.note, let i = lastIndex(where: { $0.note == n }), i >= sent else { return append(c) }
    switch (self[i].act, c.act) {
    case (.text(_, _, let was), .text(_, let body, _)): self[i].act = .text(note: n, body: body, was: was)
    case (.add(var d), .text(_, let body, _)): d.body = body; self[i].act = .add(note: d)
    case (.marks, .marks): self[i].act = c.act
    default: append(c)
    }
  }
}

// MARK: - on the phone

extension Workspace {
  /// Shows a change before the Mac has it. Leaves everything alone when what it is about is gone.
  public mutating func apply(_ c: Change, now: Int64 = nowMs()) {
    func at(_ id: String) -> Int? { notes.firstIndex { $0.id == id } }
    /// Changes one note and says when the reviewer touched it.
    func edit(_ id: String, _ body: (inout Note) -> Void) {
      guard let i = at(id) else { return }
      body(&notes[i])
      notes[i].updatedAt = now
      notes[i].reviewerAt = now
    }
    func judge(_ screen: String?, _ v: Verdict) {
      guard let i = screens.firstIndex(where: { $0.id == screen }), screens[i].verdict != v else { return }
      (screens[i].verdict, screens[i].verdictAt, screens[i].updatedAt) = (v, v == .unreviewed ? nil : now, now)
    }
    func say(_ id: String, _ text: String) {
      let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !t.isEmpty { edit(id) { $0.replies.append(Reply(id: c.id, noteId: id, author: "reviewer", body: t, createdAt: now)) } }
    }
    switch c.act {
    case .add(let d):
      guard d.versionId == version.id, at(c.id) == nil else { return }
      notes.append(d.note(id: c.id, now: now))
      judge(d.screenId, .needsWork)
    case .text(let id, let body, let was):
      edit(id) { $0.body = Change.join($0.body, was: was, body: body) }
      if let n = notes.first(where: { $0.id == id }), n.needsAgent, !n.isEmpty { judge(n.screenId, .needsWork) }
    case .marks(let id, let marks, let t): edit(id) { ($0.marks, $0.markedAt) = (marks, t) }
    case .span(let id, let a, let b): edit(id) { ($0.time, $0.until) = (a, Store.end(a, b)) }
    case .reply(let id, let body): say(id, body)
    case .accept(let id, _, let reply):
      say(id, reply)
      if let i = at(id) { (notes[i].status, notes[i].updatedAt) = (.closed, now) }
    case .reopen(let id, let reply):
      edit(id) { ($0.status, $0.assignee) = (.open, "") }
      say(id, reply)
    case .status(let id, let s, let who): if let i = at(id) { (notes[i].status, notes[i].assignee) = (s, who) }
    case .remove(let id, let v):
      let on = notes.first { $0.id == id }?.screenId
      notes.removeAll { $0.id == id }
      if let v { judge(on, v) }
    case .restore: break  // it is not here to show, and comes back with the next copy from the Mac
    case .verdict(let id, let v, _): judge(id, v)
    case .sent(_, let ids, let t): for i in notes.indices where ids.contains(notes[i].id) && notes[i].reviewerAt <= t { notes[i].handedOffAt = t }
    }
  }
}

// MARK: - on the Mac

extension Store {
  /// Does what the reviewer did on the phone. Each change on its own, so one that cannot be done does not hold up the rest.
  /// Throws only when the data cannot be written at all, and then the phone tries again later.
  public func perform(_ changes: [Change]) throws -> [Change.Outcome] {
    try changes.map { c in
      if let hit = try arrived(c.id) { return hit }
      do {
        return try db.transaction {
          let made = try carryOut(c)
          try db.run("INSERT INTO arrived (id, note_id, created_at) VALUES (?,?,?)", [c.id, num(made, "note"), nowMs()])
          return Change.Outcome(id: c.id, note: made)
        }
      } catch {
        let why = (error as? Refused)?.why ?? error.localizedDescription.components(separatedBy: "\n")[0]
        if !(error is Refused), ["locked", "busy", "disk", "readonly", "unable to open"].contains(where: why.contains) { throw error }
        // Remembered too, in case the answer gets lost on the way.
        try db.run("INSERT OR IGNORE INTO arrived (id, problem, created_at) VALUES (?,?,?)", [c.id, why, nowMs()])
        return Change.Outcome(id: c.id, problem: why)
      }
    }
  }

  private struct Refused: Error { var why: String }

  private func arrived(_ id: String) throws -> Change.Outcome? {
    try db.query("SELECT * FROM arrived WHERE id = ?", [id]).first.map { r in Change.Outcome(id: id, note: r.io("note_id").map { "n\($0)" }, problem: r["problem"].string) }
  }

  /// Returns the id of a note it made.
  private func carryOut(_ c: Change) throws -> String? {
    guard c.id.count > 8, c.id.count < 64, Change.isNew(c.id) else { throw Refused(why: "This change has no proper id.") }
    /// Finds a note by its number, or by the id it had on the phone.
    func note(_ ref: String, archived: Bool = false) throws -> Note {
      let id = Change.isNew(ref) ? try arrived(ref)?.note : ref
      guard let id, Store.parse(id)?.table == "note", let n = try getNote(id), archived || n.archivedAt == nil, try deleted(id) == nil else { throw Refused(why: "This note is no longer there.") }
      return n
    }
    func judge(_ id: String?, _ v: Verdict) throws {
      if let id, let s = try getScreen(id), s.kind == .screen, s.verdict != v, try deleted(id) == nil { try setVerdict(id, v) }
    }
    switch c.act {
    case .add(let d):
      for (ref, table) in [(Optional(d.versionId), "version"), (d.screenId, "screen"), (d.flowId, "flow"), (d.linkId, "link"), (d.captureId, "capture")] {
        guard let ref else { continue }
        let p = Store.parse(ref)
        guard p?.table == table, try deleted(ref) == nil, try !db.query("SELECT 1 FROM \(table) WHERE id = ?", [p?.id]).isEmpty else {
          throw Refused(why: "The \(table == "capture" ? "screen" : table) this note is about is no longer there.")
        }
      }
      let n = try addNote(
        versionId: d.versionId, target: d.target, screenId: d.screenId, flowId: d.flowId, linkId: d.linkId, captureId: d.captureId, body: d.body, marks: d.marks, time: d.time, until: d.until,
        markedAt: d.markedAt)
      try judge(d.screenId, .needsWork)
      return n.id
    case .text(let ref, let body, let was):
      let n = try note(ref), text = Change.join(n.body, was: was, body: body)
      try setNote(n.id, body: text)
      if n.needsAgent, !(text.isEmpty && n.marks.isEmpty) { try judge(n.screenId, .needsWork) }
    case .marks(let ref, let marks, let t): try setNote(note(ref).id, marks: marks, markedAt: .some(t))
    case .span(let ref, let a, let b): try setNote(note(ref).id, span: .some(a.map { Span($0, b) }))
    case .reply(let ref, let body):
      let t = body.trimmingCharacters(in: .whitespacesAndNewlines), n = try note(ref)
      if !t.isEmpty { try addReply(n.id, t, author: "reviewer") }
    case .accept(let ref, let fix, let reply):
      let n = try note(ref)
      if n.status == .closed { return nil }
      guard n.status == .resolved else { throw Refused(why: "Note \(n.id.dropFirst()) is open again, so there was no fix to accept.") }
      guard fix == nil || fix == n.fixCaptureId else { throw Refused(why: "Note \(n.id.dropFirst()) has a newer fix. Look at that one first.") }
      if !reply.isEmpty { try addReply(n.id, reply, author: "reviewer") }
      try accept(n.id)
    case .reopen(let ref, let reply):
      let n = try note(ref)
      // An agent may be on it again already. Then this is only a comment.
      if n.needsAgent { if !reply.isEmpty { try addReply(n.id, reply, author: "reviewer") } } else { try reopen(n.id, reply: reply) }
    case .status(let ref, let s, let who): try edit(note(ref).id, ["status": s.rawValue, "assignee": who])
    case .remove(let ref, let v):
      let n = try note(ref, archived: true)
      if n.archivedAt == nil { try setArchived(n.id, true) }
      if let v { try judge(n.screenId, v) }
    case .restore(let ref, let v):
      let n = try note(ref, archived: true)
      try setArchived(n.id, false)
      if let v { try judge(n.screenId, v) }
    case .verdict(let id, let v, let capture):
      guard Store.parse(id)?.table == "screen", let s = try getScreen(id), try deleted(id) == nil else { throw Refused(why: "This screen is no longer there.") }
      guard v != .good || capture == nil || capture == s.latest?.id else { throw Refused(why: "\(s.fullTitle) has a new capture. Look at that one first.") }
      try judge(id, v)
    case .sent(let id, _, _):
      guard Store.parse(id)?.table == "handoff", let h = try getHandoff(id) else { throw Refused(why: "This hand off is no longer there.") }
      try markSent(h)
    }
    return nil
  }
}
