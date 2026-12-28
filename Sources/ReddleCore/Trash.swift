import Foundation

// Deleting hides something and keeps it until it is put back or deleted for good.
// Archiving, which agents do with finished work, hides it the same way.

/// Something hidden, outermost only: a deleted project is one of these, not one for every screen in it.
public struct Removed: Codable, Identifiable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case project, version, flow, screen, step, decision }
  public var id: String
  public var kind: Kind
  public var name: String
  /// The project and version it was in. Empty for a project.
  public var place: String
  public var at: Int64
  /// False when an agent archived it.
  public var deleted: Bool
  public var contents: Contents
}

/// What goes along with a project, version, flow or screen.
public struct Contents: Codable, Equatable, Sendable {
  public var versions = 0, screens = 0, notes = 0
  /// Notes an agent is working on.
  public var inProgress = 0
  /// The project, when this is its last version.
  public var takes: String?
  /// How many things in it were deleted or archived before. Only `everything` counts them.
  public var earlier: Int?
  public init() {}
}

public struct Erased: Codable, Equatable, Sendable {
  public var ids: [String]
  public var bytes: Int64
  /// Backups that could not be changed, so they still hold a copy.
  public var skipped: [String]
}

extension Store {
  static let deletable = ["project", "version", "flow", "screen"]
  /// The column that has to be free before something new can take the name.
  private static let nameColumn = ["project": "slug", "version": "name", "flow": "key", "screen": "key"]
  private static let mark = "~deleted-"

  /// A slug, key or version name without the mark it carries while deleted.
  static func bare(_ s: String) -> String {
    guard let r = s.range(of: mark, options: .backwards), !s[r.upperBound...].isEmpty, s[r.upperBound...].allSatisfy(\.isNumber) else { return s }
    return String(s[..<r.lowerBound])
  }

  private func row(_ ref: String) throws -> (table: String, id: Int64, row: Row) {
    guard let (table, id) = Store.parse(ref), Store.deletable.contains(table) else { throw ReddleError("\(ref) is not a project, version, flow or screen") }
    guard let r = try db.query("SELECT * FROM \(table) WHERE id = ?", [id]).first else { throw ReddleError("There is no \(table) \(ref)") }
    return (table, id, r)
  }

  /// The deleted thing this is, or is part of. Nil while it is still there.
  public func deleted(_ ref: String) throws -> String? {
    guard let (table, id) = Store.parse(ref), let r = try db.query("SELECT * FROM \(table) WHERE id = ?", [id]).first else { return nil }
    for (c, letter) in [("project_id", "p"), ("version_id", "v"), ("flow_id", "f"), ("screen_id", "s"), ("note_id", "n")] {
      guard let up = r.io(c) else { continue }
      if table == "screen", c == "flow_id" { continue }  // it can outlive its flow
      if let hit = try deleted("\(letter)\(up)") { return hit }
    }
    return r.io("deleted_at") != nil ? ref : nil
  }

  /// Agents get told, so they do not work on something the user threw away.
  public func checkPresent(_ ref: String) throws {
    guard let gone = try deleted(ref) else { return }
    let what = gone == ref ? "\(ref) was deleted." : "\(ref) is part of \(gone), which was deleted."
    throw ReddleError("\(what) There is nothing left to do on it. If the user wants it back: reddle restore \(gone)")
  }

  // MARK: delete and put back

  public func contents(_ ref: String) throws -> Contents {
    let (table, id, r) = try row(ref)
    var c = Contents()
    func count(_ ws: Workspace, _ on: (Screen) -> Bool, _ about: (Note) -> Bool) {
      let screens = ws.screens.filter(on), ids = Set(screens.map(\.id)), links = Set(ws.links.filter { ids.contains($0.fromId) || ids.contains($0.toId) }.map(\.id))
      let notes = ws.notes.filter { !$0.isEmpty && (about($0) || $0.screenId.map(ids.contains) ?? false || $0.linkId.map(links.contains) ?? false) }
      c.screens += screens.count { $0.kind == .screen }
      c.notes += notes.count
      c.inProgress += notes.count { $0.status == .inProgress }
    }
    switch table {
    case "project":
      let all = try versions(of: ref)
      c.versions = all.count
      for v in all { count(try workspace(v.id), { _ in true }, { _ in true }) }
    case "version":
      let project = "p\(r.i("project_id"))"
      count(try workspace(ref), { _ in true }, { _ in true })
      if r.io("archived_at") == nil, try versions(of: project).count == 1 { c.takes = project }
    default:
      // What left together counts together, so this reads the version as it was.
      // An archived flow left alone: its screens are still in the review.
      let gone = r.io("deleted_at"), flow = "f\(id)", archived = r.io("archived_at") != nil, alone = archived && gone == nil, ws = try workspace("v\(r.i("version_id"))", archived: archived)
      count(
        Workspace(project: ws.project, version: ws.version, flows: ws.flows, screens: ws.screens, links: ws.links, notes: ws.notes.filter { $0.archivedAt == nil }, lastHandoff: nil),
        { table == "screen" ? $0.id == ref : !alone && $0.flowId == flow && $0.deletedAt == gone && ($0.archivedAt == nil) == (gone == nil) }, { table == "flow" && $0.flowId == flow })
    }
    return c
  }

  /// All that deleting these for good takes, also what was hidden in them before. Each thing counts once.
  public func everything(_ refs: [String]) throws -> Contents {
    let roots = try refs.flatMap(roots), c = try claims(db, roots, [:]), these = Set(roots.map { "\($0.table)\($0.id)" })
    let versions = Store.list(c.versions), screens = Store.list(c.screens)
    var out = Contents(), shut = Set<String>(), earlier = 0
    /// Hidden before these were. What is inside it does not count as one more.
    func note(_ table: String, _ r: Row, within up: String?) {
      guard r.io("archived_at") != nil, !these.contains("\(table)\(r.i("id"))") else { return }
      shut.insert("\(table)\(r.i("id"))")
      if up.map(shut.contains) != true { earlier += 1 }
    }
    for r in try db.query("SELECT * FROM version WHERE id IN (\(versions))") { note("version", r, within: nil) }
    let flows = try db.query("SELECT * FROM flow WHERE version_id IN (\(versions)) OR id IN (\(Store.list(roots.filter { $0.table == "flow" }.map(\.id))))")
    for r in flows { note("flow", r, within: "version\(r.i("version_id"))") }
    for r in try db.query("SELECT * FROM screen WHERE id IN (\(screens))") {
      if r.s("kind") == "screen" { out.screens += 1 }
      let along = r.io("deleted_at") != nil && flows.contains { $0.i("id") == r.io("flow_id") && $0.io("deleted_at") == r.io("deleted_at") }
      note("screen", r, within: along ? "flow\(r.i("flow_id"))" : "version\(r.i("version_id"))")
    }
    for n in try notes(where: "n.id IN (\(Store.list(c.notes)))") where !n.isEmpty {
      out.notes += 1
      guard n.archivedAt != nil else { out.inProgress += n.status == .inProgress ? 1 : 0; continue }
      let up = [n.screenId, n.flowId, n.versionId].compactMap { $0.map { ref in let (t, id) = Store.parse(ref)!; return "\(t)\(id)" } }
      if shut.isDisjoint(with: up) { earlier += 1 }
    }
    out.versions = c.versions.count
    out.earlier = earlier
    return out
  }

  /// Hides these, and frees their names. A flow takes its screens along, and the last version takes its project.
  /// Returns what was deleted, which is what `putBack` needs.
  @discardableResult
  public func delete(_ refs: [String]) throws -> [String] {
    var out: [String] = []
    try db.transaction {
      let t = nowMs()
      func hide(_ table: String, _ id: Int64) throws {
        try db.run("UPDATE \(table) SET archived_at = ?1, deleted_at = ?1, updated_at = ?1, \(Store.nameColumn[table]!) = \(Store.nameColumn[table]!) || '\(Store.mark)' || id WHERE id = ?2", [t, id])
      }
      for ref in refs {
        var ref = ref.lowercased()
        if try deleted(ref) != nil { continue }
        if let project = try contents(ref).takes { ref = project }
        let (table, id, r) = try row(ref)
        if table == "flow", r.io("archived_at") == nil { for s in try db.query("SELECT id FROM screen WHERE flow_id = ? AND archived_at IS NULL", [id]) { try hide("screen", s.i("id")) } }
        try hide(table, id)
        out.append(ref)
      }
    }
    return out
  }

  /// For deleting for good, where nothing may go that was not named: hides these and returns them, or stops when something bigger would go.
  public func deleteOnly(_ refs: [String]) throws -> [String] {
    try db.transaction {
      var out: [String] = []
      for ref in refs.map({ $0.lowercased() }) where !out.contains(ref) {
        if try row(ref).row.io("archived_at") == nil {
          let up = try deleted(ref), last = try up == nil ? contents(ref).takes : nil
          if let all = up ?? last {
            if out.contains(all) { continue }
            let why = up != nil ? "is part of \(all), which was deleted" : "is the last version in \(all), and a project without versions goes too"
            throw ReddleError("\(ref) \(why). Nothing was deleted. If the user wants all of \(Store.plain(try name(all))) gone for good: reddle rm \(all) --forever")
          }
          try delete([ref])
        }
        out.append(ref)
      }
      return out
    }
  }

  public func name(_ ref: String) throws -> String {
    let (table, _, r) = try row(ref)
    return table == "screen" ? screen(r, []).fullTitle : Store.bare(r.s("name"))
  }

  /// The name it gets when it is put back: its own, or "Fernway (restored)" when something new has that name now.
  public func nameWhenPutBack(_ ref: String) throws -> String {
    let table = try row(ref).table
    let name = try name(ref)
    if table == "screen" { return name }
    var out = name, n = 1
    while try taken(out, ref) { (out, n) = (n == 1 ? "\(name) (restored)" : "\(name) (restored \(n))", n + 1) }
    return out
  }

  private func taken(_ name: String, _ ref: String) throws -> Bool {
    let (table, id, r) = try row(ref)
    let parent = table == "project" ? "1" : table == "version" ? "project_id = \(r.i("project_id"))" : "version_id = \(r.i("version_id"))"
    return try !db.query("SELECT 1 FROM \(table) WHERE name = ? COLLATE NOCASE AND deleted_at IS NULL AND id != ? AND \(parent)", [name, id]).isEmpty
  }

  @discardableResult
  public func putBack(_ ref: String, as given: String? = nil) throws -> String {
    try db.transaction {
      let (table, id, r) = try row(ref)
      let t = nowMs(), gone = r.io("deleted_at")
      if let up = try deleted(ref), up != ref { throw ReddleError("\(ref) is part of \(up), which is deleted too. Restore \(up) first.") }
      let name = try given.map(Store.tidyName) ?? nameWhenPutBack(ref)
      if table != "screen", try taken(name, ref) { throw ReddleError("That name is already in use") }
      func show(_ table: String, _ id: Int64) throws {
        let column = Store.nameColumn[table]!
        try db.run("UPDATE \(table) SET archived_at = NULL, deleted_at = NULL, updated_at = ? WHERE id = ?", [t, id])
        guard gone != nil, let r = try db.query("SELECT * FROM \(table) WHERE id = ?", [id]).first else { return }
        if table == "version" { return try db.run("UPDATE version SET name = ? WHERE id = ?", [name, id]) }
        let within = table == "project" ? "1" : "version_id = \(r.i("version_id"))", own = Store.bare(r.s(column))
        var key = own, n = 2
        while try !db.query("SELECT 1 FROM \(table) WHERE \(column) = ? AND id != ? AND \(within)", [key, id]).isEmpty { (key, n) = ("\(own)-\(n)", n + 1) }
        try db.run("UPDATE \(table) SET \(column) = ? WHERE id = ?", [key, id])
      }
      if table == "flow", let gone { for s in try db.query("SELECT id FROM screen WHERE flow_id = ? AND deleted_at = ?", [id, gone]) { try show("screen", s.i("id")) } }
      try show(table, id)
      if table != "screen" { try db.run("UPDATE \(table) SET name = ? WHERE id = ?", [name, id]) }
      return name
    }
  }

  private static func tidyName(_ s: String) throws -> String {
    let name = s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    if name.isEmpty { throw ReddleError("Enter a name") }
    return name
  }

  /// Renames a project or version. A project keeps its slug, so agents that still use the old name find it.
  public func rename(_ ref: String, to given: String) throws {
    try db.transaction {
      let name = try Store.tidyName(given)
      if try taken(name, ref) { throw ReddleError("That name is already in use") }
      try edit(ref, ["name": name])
    }
  }

  // MARK: the list

  /// Everything hidden, newest first.
  public func removed() throws -> [Removed] {
    var out: [Removed] = []
    func add(_ id: String, _ kind: Removed.Kind, _ name: String, _ place: String, _ archived: Int64, _ deleted: Int64?) throws {
      out.append(Removed(id: id, kind: kind, name: name, place: place, at: deleted ?? archived, deleted: deleted != nil, contents: try contents(id)))
    }
    for p in try projects(archived: true) {
      if let at = p.archivedAt { try add(p.id, .project, p.name, "", at, p.deletedAt); continue }
      for v in try versions(of: p.id, archived: true) {
        if let at = v.archivedAt { try add(v.id, .version, v.name, p.name, at, v.deletedAt); continue }
        let vid = try num(v.id, "version"), place = "\(p.name) / \(v.name)"
        let flows = try db.query("SELECT * FROM flow WHERE version_id = ? AND archived_at IS NOT NULL", [vid]).map(flow)
        for f in flows { try add(f.id, .flow, f.name, place, f.archivedAt!, f.deletedAt) }
        for s in try db.query("SELECT * FROM screen WHERE version_id = ? AND archived_at IS NOT NULL", [vid]).map({ screen($0, []) }) {
          if s.deletedAt != nil, flows.contains(where: { $0.id == s.flowId && $0.deletedAt == s.deletedAt }) { continue }
          try add(s.id, Removed.Kind(rawValue: s.kind.rawValue) ?? .screen, s.fullTitle, place, s.archivedAt!, s.deletedAt)
        }
      }
    }
    return out.sorted { $0.at > $1.at }
  }

  // MARK: disk space

  private static func size(_ url: URL) -> Int64 {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
    if let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true { return Int64(v.fileSize ?? 0) }
    guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
    return walk.reduce(0) { sum, f in sum + Int64((try? (f as? URL)?.resourceValues(forKeys: keys))?.fileSize ?? 0) }
  }

  public struct Usage: Equatable, Sendable {
    /// Everything Reddle keeps, with its database and backups.
    public var total: Int64
    /// Captures and handoffs of each project and version.
    public var each: [String: Int64]
    /// What deleting a hidden thing for good frees.
    public var freed: [String: Int64]
    public var allFreed: Int64
  }

  public func usage() throws -> Usage {
    var known: [String: Int64] = [:]
    func size(_ files: Set<String>) -> Int64 {
      files.reduce(0) { sum, f in
        if known[f] == nil { known[f] = Store.size(f.hasPrefix("/") ? URL(fileURLWithPath: f) : mediaDir.appendingPathComponent(f)) }
        return sum + known[f]!
      }
    }
    var files: [String: Set<String>] = [:]
    for r in try db.query("SELECT DISTINCT v.id vid, v.project_id pid, c.file file FROM capture c JOIN screen s ON s.id = c.screen_id JOIN version v ON v.id = s.version_id") {
      for id in ["v\(r.i("vid"))", "p\(r.i("pid"))"] { files[id, default: []].insert(r.s("file")) }
    }
    for r in try db.query("SELECT v.id vid, v.project_id pid, h.dir dir FROM handoff h JOIN version v ON v.id = h.version_id") {
      guard let dir = handoffFolder(r.s("dir")) else { continue }
      for id in ["v\(r.i("vid"))", "p\(r.i("pid"))"] { files[id, default: []].insert(dir.path) }
    }
    let gone = try removed().map(\.id), shown = shownInHandoffs()
    func freed(_ refs: [String]) throws -> Int64 {
      let c = try claims(db, refs.flatMap(roots), shown), s = Store.list(c.screens)
      let own = try db.query("SELECT DISTINCT file FROM capture WHERE screen_id IN (\(s)) AND file NOT IN (SELECT file FROM capture WHERE screen_id NOT IN (\(s)))").map { $0.s("file") }
      return size(Set(own + c.folders.compactMap { handoffFolder($0)?.path }))
    }
    return Usage(total: Store.size(home), each: files.mapValues(size), freed: try Dictionary(uniqueKeysWithValues: gone.map { ($0, try freed([$0])) }), allFreed: try freed(gone))
  }

  // MARK: for good

  private struct Root { var table: String; var id, created: Int64 }
  private struct Claims { var roots: [Root] = []; var versions: [Int64] = [], screens: [Int64] = [], notes: [Int64] = [], handoffs: [Int64] = []; var folders: Set<String> = [], files: Set<String> = [] }
  private static func list(_ ids: [Int64]) -> String { ids.map(String.init).joined(separator: ",") }

  /// The rows to remove. Everything below them goes along by itself.
  private func roots(_ ref: String) throws -> [Root] {
    let (table, id, r) = try row(ref)
    var out = [Root(table: table, id: id, created: r.i("created_at"))]
    if table == "flow", let gone = r.io("deleted_at") {
      out += try db.query("SELECT id, created_at FROM screen WHERE flow_id = ? AND deleted_at = ?", [id, gone]).map { Root(table: "screen", id: $0.i("id"), created: $0.i("created_at")) }
    }
    return out
  }

  /// What these rows hold in one database, the live one or a backup. An id can mean something else in a backup, so the time has to match too.
  private func claims(_ d: Database, _ roots: [Root], _ shown: [String: Set<String>]) throws -> Claims {
    var c = Claims()
    c.roots = try roots.filter { try !d.query("SELECT 1 FROM \($0.table) WHERE id = ? AND created_at = ?", [$0.id, $0.created]).isEmpty }
    func ids(_ table: String) -> String { Store.list(c.roots.filter { $0.table == table }.map(\.id)) }
    c.versions = try d.query("SELECT id FROM version WHERE id IN (\(ids("version"))) OR project_id IN (\(ids("project")))").map { $0.i("id") }
    let versions = Store.list(c.versions)
    c.screens = try d.query("SELECT id FROM screen WHERE id IN (\(ids("screen"))) OR version_id IN (\(versions))").map { $0.i("id") }
    let screens = Store.list(c.screens)
    c.files = Set(try d.query("SELECT DISTINCT file FROM capture WHERE screen_id IN (\(screens))").map { $0.s("file") })
    // A handoff folder has pictures and words of every note in it, so it goes when any of them does. An agent can pick up the rest again.
    c.notes = try d.query("SELECT id FROM note WHERE version_id IN (\(versions)) OR screen_id IN (\(screens)) OR flow_id IN (\(ids("flow"))) OR link_id IN (SELECT id FROM link WHERE from_id IN (\(screens)) OR to_id IN (\(screens)))")
        .map { $0.i("id") }
    let notes = Set(c.notes.map { "n\($0)" })
    let refs = Set(c.screens.map { "s\($0)" } + c.roots.filter { $0.table == "flow" }.map { "f\($0.id)" })
    for h in try d.query("SELECT id, version_id, note_ids, dir FROM handoff") {
      let dir = h.s("dir")
      guard c.versions.contains(h.i("version_id")) || !notes.isDisjoint(with: Store.json(h.s("note_ids"), [String]())) || !refs.isDisjoint(with: shown[(dir as NSString).lastPathComponent] ?? []) else { continue }
      c.handoffs.append(h.i("id"))
      c.folders.insert(dir)
    }
    return c
  }

  /// The screens and flows in each handoff folder. A note can be long gone from the database while the folder still has its picture.
  private func shownInHandoffs() -> [String: Set<String>] {
    struct File: Decodable {
      struct Item: Decodable { var screenId, flowId: String?; var linkScreens: [String]? }
      var notes: [Item]
    }
    var out: [String: Set<String>] = [:]
    for f in (try? FileManager.default.contentsOfDirectory(at: handoffDir, includingPropertiesForKeys: nil)) ?? [] {
      guard let d = try? Data(contentsOf: f.appendingPathComponent("notes.json")), let file = try? JSONDecoder().decode(File.self, from: d) else { continue }
      out[f.lastPathComponent] = Set(file.notes.flatMap { [$0.screenId, $0.flowId].compactMap { $0 } + ($0.linkScreens ?? []) })
    }
    return out
  }

  private func handoffFolder(_ dir: String) -> URL? {
    let name = (dir as NSString).lastPathComponent
    guard name.range(of: "^h[0-9]+-", options: .regularExpression) != nil else { return nil }
    return handoffDir.appendingPathComponent(name)
  }

  /// Removes hidden things from the database, from every backup and from disk. There is no way back.
  public func erase(_ refs: [String]) throws -> Erased {
    var out = Erased(ids: refs, bytes: 0, skipped: []), files = Set<String>(), folders = Set<String>()
    let shown = shownInHandoffs()
    try backup("before-delete")  // loses the same things below, and keeps the rest safe
    func sweep(_ d: Database, _ all: [Root]) throws -> Bool {
      try d.transaction {
        let c = try claims(d, all, shown)
        for r in c.roots { try d.run("DELETE FROM \(r.table) WHERE id = ?", [r.id]) }
        try d.run("DELETE FROM handoff WHERE id IN (\(Store.list(c.handoffs)))")
        files.formUnion(c.files)
        folders.formUnion(c.folders)
        return !c.roots.isEmpty
      }
    }
    let all = try db.transaction {
      let all = try refs.flatMap { ref -> [Root] in
        guard try row(ref).row.io("archived_at") != nil else { throw ReddleError("\(ref) is not deleted, so it stays") }
        return try roots(ref)
      }
      _ = try sweep(db, all)
      return all
    }
    for url in try backups() {
      do {
        let d = try Database(path: url.path)
        if try sweep(d, all) { try d.run("VACUUM") }
        try d.run("PRAGMA journal_mode = DELETE")  // leaves no second file next to the backup
      } catch { out.skipped.append(url.lastPathComponent) }
    }
    try db.transaction {  // nobody can start using one of these files meanwhile
      for url in try unusedMedia() where files.contains("\(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)") {
        out.bytes += try Store.discard(url)
        dropSmall(of: url)
      }
      let used = Set(try db.query("SELECT dir FROM handoff").map { $0.s("dir") })
      for f in folders where !used.contains(f) { if let url = handoffFolder(f), FileManager.default.fileExists(atPath: url.path) { out.bytes += try Store.discard(url) } }
    }
    _ = try? db.query("VACUUM")
    return out
  }

  private static func discard(_ url: URL) throws -> Int64 {
    let n = size(url)
    try FileManager.default.removeItem(at: url)
    return n
  }

  /// Handoff folders that neither the database nor a backup knows.
  public func unusedHandoffs() throws -> [URL] {
    var used = Set(try db.query("SELECT dir FROM handoff").map { ($0.s("dir") as NSString).lastPathComponent })
    for b in try backups() { used.formUnion(((try? Database(path: b.path, readOnly: true).query("SELECT dir FROM handoff")) ?? []).map { ($0.s("dir") as NSString).lastPathComponent }) }
    let all = (try? FileManager.default.contentsOfDirectory(at: handoffDir, includingPropertiesForKeys: nil)) ?? []
    return all.filter { handoffFolder($0.lastPathComponent) != nil && !used.contains($0.lastPathComponent) }
  }
}
