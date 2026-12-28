import AppKit
import Foundation
import ReddleCore

setvbuf(stdout, nil, _IOLBF, 0)

func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

func printJSON<T: Encodable>(_ v: T) {
  let e = JSONEncoder()
  e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  print(String(decoding: try! e.encode(v), as: UTF8.self))
}

let env = ProcessInfo.processInfo.environment
/// The worktree or folder this command runs in.
let here = Place.current()

/// "reviewer" belongs to the person using the app. Agents cannot sign with it.
func agentName(_ a: Args) -> String {
  if let n = a["as"] ?? env["REDDLE_AGENT"], !n.isEmpty { return slugify(n).isEmpty ? "Agent" : Store.agent(n) }
  if env["CLAUDECODE"] != nil { return "Claude" }
  if env.keys.contains(where: { $0.hasPrefix("CODEX_") }) { return "Codex" }
  if env.keys.contains(where: { $0.hasPrefix("ANTIGRAVITY_") || $0.hasPrefix("GEMINI_CLI") }) { return "Gemini" }
  return "Agent"
}

func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n) \(n == 1 ? one : many ?? one + "s")" }
func quoted(_ s: String) -> String { "\"\(s)\"" }
func fileURL(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL }

struct CLI {
  let a: Args
  let store: Store
  var json: Bool { a.has("json") }
  var agent: String { agentName(a) }
  var rest: [String] { Array(a.positional.dropFirst()) }

  // MARK: scope

  func project(required: Bool = true) throws -> Project? {
    guard let name = a["project"] else {
      let all = try store.projects()
      if all.count == 1 { return all[0] }
      if !required { return nil }
      throw ReddleError(all.isEmpty ? "There are no projects yet. Use -p to name one." : "Which project? Use -p with one of: \(all.map(\.name).joined(separator: ", "))")
    }
    if let p = try store.findProject(name) { try store.checkPresent(p.id); return p }
    throw ReddleError("There is no project \(quoted(name)). Projects: \(try store.projects().map(\.name).joined(separator: ", "))")
  }

  func version() throws -> Version {
    if let v = a["version"], let p = Store.parse(v), p.table == "version", let hit = try store.getVersion(v.lowercased()) { try store.checkPresent(hit.id); return hit }
    let p = try project()!
    let all = try store.versions(of: p.id)
    guard let name = a["version"] else {
      if all.count == 1 { return all[0] }
      throw ReddleError(all.isEmpty ? "\(p.name) has no versions yet" : "Which version of \(p.name)? Use -v with one of: \(all.map(\.name).joined(separator: ", "))")
    }
    if let v = try store.findVersion(p, name) { return v }
    throw ReddleError("\(p.name) has no version \(quoted(name)). Versions: \(all.map(\.name).joined(separator: ", "))")
  }

  /// All versions the -p and -v options cover. No options means everything.
  func versions() throws -> [Version] {
    if a["version"] != nil { return [try version()] }
    let ps = a["project"] != nil ? [try project()!] : try store.projects()
    return try ps.flatMap { try store.versions(of: $0.id) }
  }

  func screen(_ ref: String) throws -> Screen {
    if let p = Store.parse(ref), p.table == "screen", let s = try store.getScreen(ref.lowercased()) { try store.checkPresent(s.id); return s }
    if a["project"] == nil && a["version"] == nil {
      let hits = try store.db.query("SELECT id FROM screen WHERE key = ? AND archived_at IS NULL", [ref]).compactMap { $0["id"].int }
      if hits.count == 1 { return try store.getScreen("s\(hits[0])")! }
      if hits.isEmpty { throw ReddleError("There is no screen \(quoted(ref))") }
      throw ReddleError("\(hits.count) versions have a screen \(quoted(ref)). Add -p and -v, or use an id: \(hits.map { "s\($0)" }.joined(separator: ", "))")
    }
    let v = try version()
    guard let s = try store.findScreen(v.id, ref) else { throw ReddleError("There is no screen \(quoted(ref)) in \(v.name)") }
    return s
  }

  func note(_ ref: String) throws -> Note {
    guard let p = Store.parse(ref), p.table == "note", let n = try store.getNote(ref.lowercased()) else { throw ReddleError("There is no note \(quoted(ref)). Note ids look like n12.") }
    try store.checkPresent(n.id)
    return n
  }

  func message(or last: String? = nil) throws -> String {
    guard let m = a["message"] ?? last else { return "" }
    if m == "-" { return String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
    return m
  }

  // MARK: printing

  func line(_ n: Note, _ ws: Workspace?) -> String {
    let on: String
    switch n.target {
    case .screen: on = ws?.screens.first { $0.id == n.screenId }.map { "\($0.fullTitle) (\($0.id))" } ?? n.screenId ?? ""
    case .flow: on = "flow " + (ws?.flows.first { $0.id == n.flowId }?.name ?? n.flowId ?? "")
    case .link: on = "link " + (n.linkId ?? "")
    case .version: on = "whole version"
    }
    let body = n.body.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    let who = n.status == .inProgress && !n.assignee.isEmpty ? " by \(n.assignee)" : ""
    let ts = Store.times(of: n), at = ts.isEmpty ? "" : ts.count == 2 ? " \(ts[0])-\(ts[1])" : " at \(ts[0])"
    return "\(n.id)  [\(n.status.rawValue)\(who)]  \(on)\(at): \(body.isEmpty ? "(mark only)" : body)\(n.replies.isEmpty ? "" : "  +\(plural(n.replies.count, "reply", "replies"))")"
  }

  // MARK: commands

  func run() throws {
    guard let cmd = a.positional.first else { print(help); return }
    switch cmd {
    case "status": try status()
    case "tree": try tree()
    case "show": try show()
    case "notes": try notes()
    case "import": try importManifest()
    case "add": try add()
    case "after": try after()
    case "new": try new()
    case "link", "unlink": try link(cmd == "link")
    case "pickup": try pickup()
    case "claim", "resolve", "reply", "reopen": try act(cmd)
    case "note": try addNote()
    case "edit": try edit()
    case "move": try move()
    case "archive", "restore":
      try a.allow()
      try need("Which ids?")
      var names: [String] = []
      try store.db.transaction {
        for r in rest {
          guard cmd == "restore", try store.deleted(r) != nil else { try store.setArchived(r, cmd == "archive"); continue }
          let was = try store.name(r), now = try store.putBack(r)
          if now != was { names.append("\(r) is now \(quoted(now)), because its name was taken") }
        }
      }
      done(["ids": rest], "\(cmd == "archive" ? "Archived" : "Restored") \(rest.joined(separator: ", "))\(names.isEmpty ? "" : ". \(names.joined(separator: ", "))")")
    case "tidy": try tidy()
    case "rm": try rm()
    case "deleted": try deleted()
    case "sql": try sql()
    case "backup": try backup()
    case "gc":
      try a.allow("yes")
      let files = try store.unusedMedia(), folders = try store.unusedHandoffs()
      let bytes = files.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.path)[.size] as? Int) ?? 0) }
      let what = { (kind: String) in "\(plural(files.count, kind)), \(size(Int64(bytes)))\(folders.isEmpty ? "" : ", and \(plural(folders.count, "old handoff"))")" }
      if a.has("yes") { for f in files + folders { try FileManager.default.removeItem(at: f) }; files.forEach(store.dropSmall) }
      done(["files": files.count, "bytes": bytes, "handoffs": folders.count], a.has("yes") ? "Removed \(what("file"))" : "\(what("unused file")). Add --yes to remove.")
    case "open": try open()
    case "serve": try serve()
    case "phone": try phone()
    case "read-text":  // the app runs this in the background after you mark a capture
      try a.allow()
      for c in try rest.compactMap({ try store.getCapture($0) }) where !store.hasText(c) {
        if let img = Media.image(URL(fileURLWithPath: c.file)) { try store.saveText(try Media.ocr(img, accurate: true), for: c) }
      }
    default:
      throw ReddleError("There is no command \(quoted(cmd)). Run reddle help.")
    }
  }

  func need(_ q: String) throws { if rest.isEmpty { throw ReddleError(q) } }

  func done(_ obj: [String: Any], _ text: String) {
    if json {
      let d = try! JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
      print(String(decoding: d, as: UTF8.self))
    } else {
      print(text)
    }
  }

  func status() throws {
    try a.allow()
    let lib = try store.library()
    if json { return printJSON(lib) }
    if lib.isEmpty { return print("Nothing here yet. Add screens with: reddle add <files> -p \"My app\" -v \"1.0\"") }
    for p in lib {
      print("\(p.project.name)  (\(p.project.id))")
      for v in p.versions {
        var bits = ["\(v.reviewed) of \(plural(v.screens, "screen")) reviewed"]
        if v.open > 0 { bits.append("\(plural(v.open, "open note"))\(v.changed > 0 ? ", \(v.changed) not handed off" : "")") }
        if v.inProgress > 0 { bits.append("\(v.inProgress) in progress") }
        if v.resolved > 0 { bits.append("\(v.resolved) waiting for the reviewer") }
        if v.closed > 0 { bits.append("\(v.closed) closed") }
        print("  \(v.version.name)  (\(v.id))\(v.version.place.map { "  [\($0.name)]" } ?? "")  \(bits.joined(separator: "; "))")
      }
    }
  }

  func tree() throws {
    try a.allow("project", "version", "archived")
    let all = try versions().map { try store.workspace($0.id, archived: a.has("archived")) }
    if json { return printJSON(all) }
    for ws in all {
      print("\(ws.project.name) \(ws.version.name)  (\(ws.version.id))")
      func show(_ s: Screen) {
        let caps = s.captures.isEmpty ? "" : "  \(s.captures.count == 1 ? s.latest!.kind.rawValue : plural(s.captures.count, "capture"))"
        let out = ws.links.filter { $0.fromId == s.id }.map { "\($0.toId)\($0.label.isEmpty ? "" : " \(quoted($0.label))")" }
        let n = ws.notes.filter { $0.screenId == s.id && $0.needsAgent }.count
        print("    \(s.id)  \(s.fullTitle)  [\(s.key)]\(s.kind == .screen ? "" : "  \(s.kind.rawValue)")\(caps)  \(s.verdict.rawValue)\(n > 0 ? "  \(plural(n, "note"))" : "")\(s.archivedAt != nil ? "  archived" : "")\(out.isEmpty ? "" : "  -> \(out.joined(separator: ", "))")")
      }
      for f in ws.flows {
        print("  \(f.id)  \(f.name)\(f.archivedAt != nil ? "  archived" : "")")
        ws.screens.filter { $0.flowId == f.id }.forEach(show)
      }
      let loose = ws.screens.filter { $0.flowId == nil }
      if !loose.isEmpty { print("  no flow"); loose.forEach(show) }
    }
  }

  func show() throws {
    try a.allow("project", "version")
    try need("Show what? Pass an id such as s12 or n3.")
    for ref in rest {
      let r = ref.lowercased()
      switch Store.parse(r)?.table {
      case "project": if let v = try store.getProject(r) { printJSON(v); continue }
      case "version": if try store.getVersion(r) != nil { printJSON(try store.workspace(r)); continue }
      case "flow": if let v = try store.getFlow(r) { printJSON(v); continue }
      case "capture": if let v = try store.getCapture(r) { printJSON(v); continue }
      case "link": if let v = try store.getLink(r) { printJSON(v); continue }
      case "handoff": if let v = try store.getHandoff(r) { printJSON(v); continue }
      case "note":
        if let n = try store.getNote(r) {
          struct Full: Encodable { var note: Note; var location: Store.Location? }
          let cap = try n.captureId.flatMap { try store.getCapture($0) }
          printJSON(Full(note: n, location: n.marks.isEmpty ? nil : cap.map { store.locate(n, on: $0) }))
          continue
        }
      default:
        let s = try screen(ref)
        struct Full: Encodable { var screen: Screen; var notes: [Note] }
        printJSON(Full(screen: s, notes: try store.notes(where: "n.screen_id = ? AND n.archived_at IS NULL", [Store.parse(s.id)!.id])))
        continue
      }
      throw ReddleError("There is no \(ref)")
    }
  }

  /// Notes the scope options select, with their workspaces.
  func selected(_ keep: (Note) -> Bool) throws -> [(ws: Workspace, notes: [Note])] {
    let screenId = try a["screen"].map { try screen($0).id }
    return try versions().compactMap { v in
      let ws = try store.workspace(v.id)
      let flowId = try a["flow"].map { name -> String in
        guard let f = try store.findFlow(v.id, name) else { return "none" }
        return f.id
      }
      let inFlow = Set(ws.screens.filter { $0.flowId == flowId }.map(\.id))
      let hits = ws.notes.filter { n in
        if n.isEmpty || !keep(n) { return false }
        if let screenId, n.screenId != screenId { return false }
        if let flowId, n.flowId != flowId, !(n.screenId.map(inFlow.contains) ?? false) { return false }
        return true
      }
      return hits.isEmpty ? nil : (ws, hits)
    }
  }

  func notes() throws {
    try a.allow("project", "version", "pending", "changed", "status", "screen", "flow")
    let statuses = a.list("status")
    for s in statuses where NoteStatus(rawValue: s) == nil { throw ReddleError("--status is one of: open, in_progress, resolved, closed") }
    let out = try selected { n in
      (statuses.isEmpty || statuses.contains(n.status.rawValue)) && (!a.has("changed") || n.isChanged) && (!a.has("pending") || n.needsAgent)
    }
    if json { return printJSON(out.flatMap(\.notes)) }
    if out.isEmpty { return print("No notes match") }
    for (ws, ns) in out {
      print("\(ws.project.name) \(ws.version.name)  (\(ws.version.id))")
      for n in ns { print("  " + line(n, ws)) }
    }
  }

  /// Of all versions with notes waiting, the one that belongs to the worktree this runs in. Asks when that is not clear.
  func nearest(_ groups: [(ws: Workspace, notes: [Note])]) throws -> [(ws: Workspace, notes: [Note])] {
    func list(_ gs: [(ws: Workspace, notes: [Note])]) -> String {
      gs.map { "  -v \($0.ws.version.id)  \(Store.plain("\($0.ws.project.name) \($0.ws.version.name)")), \(plural($0.notes.count, "note"))\($0.ws.version.place.map { ", from \($0.described)" } ?? "")" }.joined(separator: "\n")
    }
    if a["version"] != nil || groups.isEmpty { return groups }
    for wanted in [Place.Match.same, .otherBranch] {
      let mine = groups.filter { $0.ws.version.match(here) == wanted }
      if mine.isEmpty { continue }
      if mine.count > 1 { throw ReddleError("Notes are waiting in several versions. Pick one with -v:\n" + list(mine)) }
      let others = groups.filter { $0.ws.version.id != mine[0].ws.version.id }
      if !others.isEmpty { err("reddle: These are the notes for \(here!.described). Notes are also waiting in:\n" + list(others)) }
      return mine
    }
    if groups.count > 1 { throw ReddleError("Notes are waiting in several versions. Pick one with -v:\n" + list(groups)) }
    if groups[0].ws.version.match(here) == .different {
      throw ReddleError(
        "No notes are waiting for \(here!.described). These belong to other work:\n\(list(groups))\nTell the user, or work on them in that folder. If the user wants the fixes made here, run this again with that -v.")
    }
    return groups
  }

  func pickup() throws {
    try a.allow("project", "version", "changed", "flow", "screen", "limit", "claim")
    var groups: [(ws: Workspace, notes: [Note])]
    if !rest.isEmpty {
      let ids = Set(try rest.map { try note($0).id })
      let all = try Set(ids.map { try note($0).versionId })
      groups = try all.sorted().map { v in
        let ws = try store.workspace(v)
        return (ws, ws.notes.filter { ids.contains($0.id) })
      }
      let found = Set(groups.flatMap(\.notes).map(\.id))
      if let gone = ids.subtracting(found).sorted().first { throw ReddleError("\(gone) is archived, or its screen is. Restore it first.") }
    } else {
      groups = try nearest(selected { a.has("changed") ? $0.isChanged : $0.status == .open })
    }
    guard var g = groups.first else { return done(["notes": 0], a.has("changed") ? "Nothing changed since the last handoff" : "No open notes") }
    if groups.count > 1 { throw ReddleError("These notes belong to different versions. Pick them up one version at a time.") }
    if let l = a["limit"] {
      guard let n = Int(l), n > 0 else { throw ReddleError("--limit must be a number above 0") }
      let order = Dictionary(uniqueKeysWithValues: g.ws.screens.enumerated().map { ($1.id, $0) })
      g.notes = Array(g.notes.sorted { ($0.screenId.flatMap { order[$0] } ?? -1, $0.createdAt) < ($1.screenId.flatMap { order[$0] } ?? -1, $1.createdAt) }.prefix(n))
    }
    if let p = g.ws.version.place, let here {
      switch g.ws.version.match(here) {
      case .different: err("reddle: These notes are about \(p.described). You are on \(here.described). Make the fixes there, unless the user wants them here.")
      case .otherBranch: err("reddle: These notes are about branch \(p.name), and this folder is on \(here.name) now. Check that this is the right branch before you change anything.")
      case .unsure where !p.isGit && !here.isGit: err("reddle: These screens came from \(p.described), and you are in \(here.described). Check that this is the right copy of the project.")
      default: break
      }
    }
    let scope = !rest.isEmpty ? "chosen" : a.has("changed") ? "changed" : "open"
    let r = try store.createHandoff(versionId: g.ws.version.id, noteIds: g.notes.map(\.id), scope: scope, author: agent)
    if !r.recorded {
      err("reddle: This sandbox can read \(store.home.path) but not write to it. The notes below are complete, but this pickup is not recorded\(a.has("claim") ? " and nothing is claimed" : "").")
      if !r.saved { err("The marked-up images could not be saved either. Open the capture itself and use the \"Where\" line under each note.") }
      err("To claim, reply to or resolve notes, ask for permission to run reddle outside the sandbox. If you cannot get it, end by telling the user what you did for each note id.")
    } else if a.has("claim") { for n in r.handoff.noteIds { try store.claim(n, by: agent) } }
    if json {
      print(r.json)
    } else {
      print(r.markdown)
      if r.saved { print("Saved to \(r.reviewFile.path)") }
    }
  }

  func act(_ cmd: String) throws {
    switch cmd {
    case "claim": try a.allow("force")
    case "resolve": try a.allow("message", "after")
    default: try a.allow("message")
    }
    try need("Which note? Pass ids such as n12.")
    // The text may also come last without -m, as in: reddle reply n3 "Which blue?"
    let words = cmd != "claim" && a["message"] == nil && rest.count > 1 && Store.parse(rest.last!) == nil ? rest.last : nil
    let ns = try (words == nil ? rest : rest.dropLast()).map(note)
    let msg = try message(or: words)
    switch cmd {
    case "claim":
      for n in ns {
        if a.has("force") { try store.edit(n.id, ["status": "open", "assignee": ""]) }
        try store.claim(n.id, by: agent)
      }
      done(["claimed": ns.map(\.id), "by": agent], "\(agent) is on \(ns.map(\.id).joined(separator: ", "))")
    case "resolve":
      if msg.isEmpty { throw ReddleError("Say what you changed with -m, so the reviewer knows what to look at") }
      let file = a["after"].map(fileURL)
      if file != nil, Set(ns.map(\.screenId)).count > 1 { throw ReddleError("These notes are on different screens. Resolve them one screen at a time when you attach a capture.") }
      for (i, n) in ns.enumerated() { try store.resolve(n.id, by: agent, message: msg, after: i == 0 ? file : nil) }
      done(["resolved": ns.map(\.id)], "Resolved \(ns.map(\.id).joined(separator: ", ")). The reviewer will check \(ns.count == 1 ? "it" : "them").")
    case "reply":
      if msg.isEmpty { throw ReddleError("Write the reply with -m") }
      for n in ns { try store.addReply(n.id, msg, author: agent) }
      done(["replied": ns.map(\.id)], "Replied on \(ns.map(\.id).joined(separator: ", "))")
    default:
      for n in ns { try store.reopen(n.id, reply: msg, author: agent) }
      done(["reopened": ns.map(\.id)], "Reopened \(ns.map(\.id).joined(separator: ", "))")
    }
  }

  func addNote() throws {
    try a.allow("project", "version", "message", "box", "point", "time", "until")
    try need("On which screen?")
    let s = try screen(rest[0])
    func nums(_ k: String, _ n: Int) throws -> [Double]? {
      guard let raw = a[k] else { return nil }
      let v = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
      guard v.count == n, v.allSatisfy({ (0...1).contains($0) }) else { throw ReddleError("--\(k) takes \(n) numbers from 0 to 1, separated by commas") }
      return v
    }
    var marks: [Mark] = []
    if let b = try nums("box", 4) { marks.append(.box(URect(x: b[0], y: b[1], w: b[2], h: b[3]))) }
    if let p = try nums("point", 2) { marks.append(.point(Pt(p[0], p[1]))) }
    let msg = try message(or: rest.count == 2 ? rest[1] : nil)
    if msg.isEmpty { throw ReddleError("Write the note with -m") }
    func seconds(_ k: String) throws -> Double? {
      guard let raw = a[k] else { return nil }
      guard let c = s.latest, c.kind == .video else { throw ReddleError("--\(k) is for videos, and \(s.id) has none") }
      guard let v = Double(raw), v >= 0, v <= c.duration ?? 0 else { throw ReddleError("--\(k) takes seconds from 0 to \(String(format: "%.2f", c.duration ?? 0))") }
      return v
    }
    if a["until"] != nil, try (seconds("until") ?? 0) <= (seconds("time") ?? .infinity) { throw ReddleError("--until needs an earlier --time to start from") }
    let n = try store.addNote(versionId: s.versionId, target: .screen, screenId: s.id, captureId: s.latest?.id, body: msg, marks: marks, time: try seconds("time"), until: try seconds("until"), author: agent)
    done(["note": n.id], "Added \(n.id) on \(s.fullTitle)")
  }

  func importManifest() throws {
    try a.allow("project", "version", "join")
    try need("Which manifest? Pass a path, or - to read from stdin.")
    let data = rest[0] == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try Data(contentsOf: fileURL(rest[0]))
    let base = rest[0] == "-" ? URL(fileURLWithPath: FileManager.default.currentDirectoryPath) : fileURL(rest[0]).deletingLastPathComponent()
    let m: Manifest
    do { m = try JSONDecoder().decode(Manifest.self, from: data) } catch let e as DecodingError {
      throw ReddleError("The manifest does not parse: \(describe(e))\nSee: reddle help manifest")
    }
    let r = try store.importManifest(m, base: base, project: a["project"], version: a["version"], author: agent, from: here, join: a.has("join"))
    if json { return printJSON(r) }
    print("\(r.project) \(r.version) (\(r.versionId)): \(r.screensAdded) added, \(r.screensUpdated) updated, \(plural(r.capturesAdded, "new capture")), \(r.capturesUnchanged) unchanged, \(plural(r.links, "link"))")
    for (k, id) in r.screens.sorted(by: { Store.parse($0.value)!.id < Store.parse($1.value)!.id }) { print("  \(id)  \(k)") }
  }

  func describe(_ e: DecodingError) -> String {
    func path(_ c: DecodingError.Context) -> String { c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".") }
    switch e {
    case .keyNotFound(let k, let c): return "\(path(c)) is missing \"\(k.stringValue)\""
    case .typeMismatch(_, let c), .valueNotFound(_, let c): return "\(path(c)): \(c.debugDescription)"
    case .dataCorrupted(let c): return "\(path(c)) \(c.debugDescription) \((c.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String ?? "")"
    @unknown default: return "\(e)"
    }
  }

  func add() throws {
    try a.allow("project", "version", "flow", "chain", "title", "state", "key", "desc", "device", "source", "before", "elements", "tags", "join")
    try need("Which files?")
    guard let pname = a["project"], let vname = a["version"] else { throw ReddleError("Name the project and version with -p and -v") }
    let files = rest.map(fileURL)
    for f in files where !FileManager.default.fileExists(atPath: f.path) { throw ReddleError("There is no file at \(f.path)") }
    let single = ["title", "state", "key", "before", "elements"].filter { a[$0] != nil }
    if files.count > 1, let s = single.first { throw ReddleError("--\(s) only works with one file. For many screens with details, use: reddle import") }
    let elements = try a["elements"].map { try JSONDecoder().decode([Element].self, from: Data(contentsOf: fileURL($0))) }
    struct Added: Encodable { var screen, key, title: String; var capture: String?; var created: Bool }
    let out = try store.db.transaction { () -> [Added] in
      let p = try store.ensureProject(pname), v = try store.ensureVersion(p, vname, from: here, join: a.has("join"))
      let flow = try a["flow"].map { try store.ensureFlow(v.id, $0) }
      var last: String?
      return try files.map { f in
        let stem = f.deletingPathExtension().lastPathComponent
        var spec = Store.ScreenSpec()
        spec.key = a["key"] ?? (a["title"] != nil ? slugify([a["title"]!, a["state"] ?? ""].joined(separator: " ")) : slugify(stem))
        spec.title = a["title"]
        (spec.state, spec.description, spec.device, spec.source, spec.flowId) = (a["state"], a["desc"], a["device"], a["source"], flow?.id)
        if a["tags"] != nil { spec.tags = a.list("tags") }
        if spec.title == nil, try store.findScreen(v.id, spec.key!) == nil { spec.title = titleFrom(stem) }
        let (s, created) = try store.upsertScreen(v.id, spec)
        if let b = a["before"], s.captures.isEmpty { try store.addCapture(s.id, file: fileURL(b), label: "before", author: agent) }
        let c = try store.addCapture(s.id, file: f, author: agent, elements: elements)
        if a.has("chain"), let last { try store.addLink(v.id, from: last, to: s.id) }
        last = s.id
        return Added(screen: s.id, key: s.key, title: s.fullTitle, capture: c?.id, created: created)
      }
    }
    if json { return printJSON(out) }
    for x in out { print("\(x.screen)  \(x.title)  [\(x.key)]  \(x.created ? "added" : x.capture == nil ? "unchanged" : "new capture")") }
  }

  /// "03-email_error" becomes "Email error".
  func titleFrom(_ stem: String) -> String {
    let words = stem.replacingOccurrences(of: "^[0-9]+[-_. ]+", with: "", options: .regularExpression)
      .replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    let w = words.isEmpty ? stem : words
    return w.prefix(1).uppercased() + w.dropFirst()
  }

  /// Stops when this version belongs to another worktree, unless --join says it is the same work.
  @discardableResult
  func enter(_ versionId: String) throws -> String {
    if let n = try store.enter(versionId, from: here, join: a.has("join")) { store.notices.append(n) }
    return versionId
  }

  func after() throws {
    try a.allow("project", "version", "label", "elements", "join")
    guard rest.count == 2 else { throw ReddleError("Usage: reddle after <screen> <file>") }
    let s = try screen(rest[0])
    let elements = try a["elements"].map { try JSONDecoder().decode([Element].self, from: Data(contentsOf: fileURL($0))) }
    let c = try store.db.transaction { () -> Capture? in
      try enter(s.versionId)
      return try store.addCapture(s.id, file: fileURL(rest[1]), label: a["label"] ?? "", author: agent, elements: elements)
    }
    done(["screen": s.id, "capture": c?.id ?? NSNull()], c == nil ? "\(s.id) already shows this exact file" : "\(s.id) \(s.fullTitle): added \(c!.id)\(s.captures.isEmpty ? "" : ". The previous capture is now \"before\"")")
  }

  func new() throws {
    try a.allow("project", "version", "flow", "desc", "from", "key", "source", "join")
    guard rest.count >= 2 else { throw ReddleError("Usage: reddle new project|version|flow|step|decision <name>") }
    let name = rest.dropFirst().joined(separator: " ")
    switch rest[0] {
    case "project":
      let p = try store.ensureProject(name, description: a["desc"])
      done(["id": p.id], "\(p.id)  \(p.name)")
    case "version":
      guard let pn = a["project"] else { throw ReddleError("Name the project with -p") }
      let v: Version
      if let from = a["from"] {
        let p = try project()!
        guard let src = try store.findVersion(p, from) else { throw ReddleError("\(p.name) has no version \(quoted(from))") }
        v = try store.copyVersion(src.id, as: name, in: p, from: here)
        if let d = a["desc"] { try store.edit(v.id, ["description": d]) }
      } else {
        v = try store.ensureVersion(store.ensureProject(pn), name, description: a["desc"], from: here, join: a.has("join"))
      }
      done(["id": v.id], "\(v.id)  \(v.name)")
    case "flow":
      let f = try store.ensureFlow(enter(version().id), name, key: a["key"], description: a["desc"])
      done(["id": f.id], "\(f.id)  \(f.name)")
    case "step", "decision":
      let v = try version()
      try enter(v.id)
      var spec = Store.ScreenSpec()
      (spec.title, spec.kind, spec.key, spec.description, spec.source) = (name, ScreenKind(rawValue: rest[0]), a["key"], a["desc"], a["source"])
      spec.flowId = try a["flow"].map { try store.ensureFlow(v.id, $0).id }
      let s = try store.upsertScreen(v.id, spec).screen
      done(["id": s.id, "key": s.key], "\(s.id)  \(s.title)  [\(s.key)]")
    default: throw ReddleError("Usage: reddle new project|version|flow|step|decision <name>")
    }
  }

  func link(_ on: Bool) throws {
    try a.allow("project", "version", "label")
    guard rest.count == 2 else { throw ReddleError("Usage: reddle \(on ? "link" : "unlink") <screen> <screen>") }
    let from = try screen(rest[0]), to = try screen(rest[1])
    guard from.versionId == to.versionId else { throw ReddleError("These screens are in different versions") }
    if on {
      let l = try store.addLink(from.versionId, from: from.id, to: to.id, label: a["label"] ?? "")
      return done(["id": l.id], "\(l.id)  \(from.fullTitle) -> \(to.fullTitle)\(l.label.isEmpty ? "" : "  \(quoted(l.label))")")
    }
    let ls = try store.workspace(from.versionId).links.filter { $0.fromId == from.id && $0.toId == to.id }
    if ls.isEmpty { throw ReddleError("\(from.id) and \(to.id) are not linked in that direction") }
    for l in ls { try store.setArchived(l.id, true) }
    done(["ids": ls.map(\.id)], "Removed the link from \(from.fullTitle) to \(to.fullTitle)")
  }

  func edit() throws {
    try a.allow("project", "version")
    guard rest.count >= 2 else { throw ReddleError("Usage: reddle edit <id> field=value ...") }
    var fields: [String: String] = [:]
    for p in rest.dropFirst() {
      guard let eq = p.firstIndex(of: "=") else { throw ReddleError("\(quoted(p)) is not field=value") }
      let k = String(p[..<eq])
      fields[k == "desc" ? "description" : k] = String(p[p.index(after: eq)...])
    }
    let id = Store.parse(rest[0]) != nil ? rest[0].lowercased() : try screen(rest[0]).id
    try store.edit(id, fields)
    done(["id": id], "Updated \(id)")
  }

  func move() throws {
    try a.allow("project", "version", "flow", "after", "before")
    try need("Which screens?")
    let ids = try rest.map { try screen($0).id }
    var flow: String?? = nil
    if let f = a["flow"] {
      flow = .some(nil)
      if f != "none" { flow = .some(try store.ensureFlow(try store.getScreen(ids[0])!.versionId, f).id) }
    }
    try store.moveScreens(ids, toFlow: flow, after: a["after"].map { try screen($0).id }, before: a["before"].map { try screen($0).id })
    done(["ids": ids], "Moved \(ids.joined(separator: ", "))")
  }

  func tidy() throws {
    try a.allow("project", "version", "screens", "dry-run")
    let r = try store.tidy(versionIds: versions().map(\.id), screens: a.has("screens"), dryRun: a.has("dry-run"))
    done(["notes": r.notes, "screens": r.screens], "\(a.has("dry-run") ? "Would archive" : "Archived") \(plural(r.notes.count, "closed note"))\(a.has("screens") ? " and \(plural(r.screens.count, "screen"))" : "")")
  }

  func size(_ bytes: Int64) -> String { bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

  /// Projects, versions, flows and screens go to the user's list of deleted things. Smaller things are gone, with a backup.
  func rm() throws {
    try a.allow("yes", "forever")
    try need("Which ids?")
    let ids = rest.map { $0.lowercased() }, big = ids.filter { "pvfs".contains($0.prefix(1)) }, small = ids.filter { !big.contains($0) }, forever = a.has("forever")
    if forever, let s = small.first { throw ReddleError("--forever is for projects, versions, flows and screens, not \(s)") }
    guard forever || a.has("yes") else { throw ReddleError("rm also deletes the notes on those screens. Add --yes, or use: reddle archive \(ids.joined(separator: " "))") }
    var said: [String] = [], out: [String: Any] = [:]
    if !small.isEmpty {
      let b = try store.backup("before-rm")
      try store.db.transaction { for r in small { try store.remove(r) } }
      out["removed"] = small; out["backup"] = b.path
      said.append("Removed \(small.joined(separator: ", ")). Backup: \(b.path)")
    }
    let gone = try big.isEmpty ? [] : store.db.transaction { () -> [String] in
      if !forever { return try store.delete(big) }
      let these = try store.deleteOnly(big)
      guard a.has("yes") else {  // the error takes the deleting back
        let list = try these.map { r in
          let kind = Removed.Kind(rawValue: Store.parse(r)!.table)!, c = try store.everything([r]), earlier = c.earlier ?? 0
          return "  \((["\(r)  \(kind.rawValue) \(quoted(try store.name(r)))"] + holds(kind, c) + (c.inProgress > 0 ? ["\(c.inProgress) in progress"] : [])).joined(separator: ", "))\(earlier > 0 ? ". That includes \(plural(earlier, "item")) deleted or archived earlier" : "")"
        }
        throw ReddleError("This removes the following from Reddle, from every backup and from disk, with all notes:\n\(list.joined(separator: "\n"))\nNobody can bring it back. Show the user this list and ask first, then add --yes.")
      }
      return these
    }
    if forever {
      let e = try store.erase(gone)
      out["removed"] = gone; out["bytes"] = e.bytes; out["skippedBackups"] = e.skipped
      said.append("Deleted \(gone.joined(separator: ", ")) for good, \(size(e.bytes)) freed\(e.skipped.isEmpty ? "" : ". These backups could not be changed and still have a copy: \(e.skipped.joined(separator: ", "))")")
    } else if !gone.isEmpty {
      out["deleted"] = gone
      said.append("Deleted \(gone.joined(separator: ", ")). To bring back: reddle restore \(gone.joined(separator: " ")). The user can do that too, under Manage projects")
    } else if !big.isEmpty { said.append("Already deleted") }
    done(out, said.joined(separator: "\n"))
  }

  func holds(_ kind: Removed.Kind, _ c: Contents) -> [String] {
    [kind == .project ? plural(c.versions, "version") : "", [.project, .version, .flow].contains(kind) ? plural(c.screens, "screen") : "", c.notes > 0 ? plural(c.notes, "note") : ""].filter { !$0.isEmpty }
  }

  func deleted() throws {
    try a.allow()
    let all = try store.removed()
    if json { return printJSON(all) }
    if all.isEmpty { return print("Nothing is deleted or archived") }
    let use = try store.usage(), day = DateFormatter()
    day.dateFormat = "yyyy-MM-dd"
    for r in all {
      print("\(r.id)  \(r.kind.rawValue) \(quoted(r.name))\(r.place.isEmpty ? "" : " in \(r.place)")  \(r.deleted ? "deleted" : "archived") \(day.string(from: Date(timeIntervalSince1970: Double(r.at) / 1000)))  \((holds(r.kind, r.contents) + [size(use.freed[r.id] ?? 0)]).joined(separator: ", "))")
    }
  }

  func sql() throws {
    try a.allow("write")
    try need("Pass a query in quotes, or: reddle sql schema")
    if rest[0] == "schema" { return print(schemaSQL) }
    let q = rest.joined(separator: " ")
    let rows: [Row]
    if a.has("write") {
      let b = try store.backup("before-sql")
      rows = try store.db.transaction { try store.db.query(q) }
      err("\(plural(store.db.changes, "row")) changed. Backup: \(b.path)")
    } else {
      do { rows = try Database.reader(path: store.db.path).query(q) } catch let e as ReddleError
        where ["readonly", "not authorized", "attached", "VACUUM"].contains(where: e.message.contains)
      {
        throw ReddleError("This query writes. Add --write if you mean it. A backup is made first.")
      }
    }
    let objs = rows.map { r in Dictionary(zip(r.columns, r.values.map(\.any)), uniquingKeysWith: { $1 }) }
    if json || !rows.isEmpty {
      print(String(decoding: try JSONSerialization.data(withJSONObject: objs, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), as: UTF8.self))
    }
  }

  func backup() throws {
    try a.allow()
    switch rest.first {
    case nil:
      let b = try store.backup()
      done(["backup": b.path], b.path)
    case "list":
      let all = try store.backups().map(\.path)
      if json { printJSON(all) } else { print(all.isEmpty ? "No backups yet" : all.joined(separator: "\n")) }
    case "restore":
      guard rest.count == 2 else { throw ReddleError("Usage: reddle backup restore <file>") }
      let named = store.backupDir.appendingPathComponent(rest[1])
      let src = FileManager.default.fileExists(atPath: named.path) ? named : fileURL(rest[1])
      let safety = try store.backup("before-restore")
      try store.restore(from: src)
      done(["restored": src.path, "backup": safety.path], "Restored \(src.lastPathComponent). What was there before is in \(safety.path)")
    default: throw ReddleError("Usage: reddle backup [list | restore <file>]")
    }
  }

  func open() throws {
    try a.allow("project", "version")
    var target = ""
    if let r = rest.first { target = Store.parse(r) != nil ? r.lowercased() : try screen(r).id } else if a["project"] != nil || a["version"] != nil { target = try version().id }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = target.isEmpty ? ["-b", "app.reddle.mac"] : ["reddle://open/\(target)"]
    try p.run()
    p.waitUntilExit()
    if p.terminationStatus != 0 { throw ReddleError("Could not open Reddle.app. Is it in /Applications?") }
    done(["opened": target], "Opened \(target.isEmpty ? "Reddle" : target)")
  }
}

// MARK: - skill

func realExecutable() -> URL {
  var size: UInt32 = 0
  _NSGetExecutablePath(nil, &size)
  var buf = [CChar](repeating: 0, count: Int(size))
  _NSGetExecutablePath(&buf, &size)
  return URL(fileURLWithPath: String(cString: buf)).resolvingSymlinksInPath()
}

func skillSource() throws -> URL {
  let exe = realExecutable()
  // Inside the app bundle, or a checkout's .build folder.
  var dir = exe.deletingLastPathComponent()
  let bundled = dir.deletingLastPathComponent().appendingPathComponent("Resources/skill/reddle")
  if FileManager.default.fileExists(atPath: bundled.path) { return bundled }
  while dir.path != "/" {
    let s = dir.appendingPathComponent("skill/reddle")
    if FileManager.default.fileExists(atPath: s.appendingPathComponent("SKILL.md").path) { return s }
    dir.deleteLastPathComponent()
  }
  throw ReddleError("Could not find the skill files next to \(exe.path)")
}

// MARK: - entry

do {
  let a = try Args(Array(CommandLine.arguments.dropFirst()))
  let cmd = a.positional.first
  if cmd == nil || cmd == "help" || a.has("help") {
    print(a.positional.dropFirst().first == "manifest" || (cmd == "import" && a.has("help")) ? manifestHelp : help)
  } else if cmd == "skill" {
    try skill(a)
  } else if cmd == "where" {
    let h = Store.defaultHome
    print("data      \(h.path)\ndatabase  \(h.appendingPathComponent("reddle.sqlite").path)\nhandoffs  \(h.appendingPathComponent("handoffs").path)\nbackups   \(h.appendingPathComponent("backups").path)\ncommand   \(realExecutable().path)\nhere      \(here?.described ?? "no project folder")")
  } else {
    // Check before opening or creating the user's normal library.
    if cmd == "serve", a.has("local"), env["REDDLE_HOME"]?.isEmpty != false {
      throw ReddleError("--local allows other programs on this Mac to read and change reviews. Set REDDLE_HOME to a separate test folder first.")
    }
    let store = try Store()
    try CLI(a: a, store: store).run()
    for n in store.notices { err("reddle: \(n)") }
  }
} catch {
  var text = (error as? ReddleError)?.message ?? error.localizedDescription
  if text.contains("readonly database") || text.contains("unable to open database file") {
    text = "Reddle cannot write to \(Store.defaultHome.path) from here. If you run in a sandbox, ask for permission to run this command outside it.\n(\(text.split(separator: "\n").first ?? ""))"
  }
  err("reddle: \(text)")
  exit(1)
}
