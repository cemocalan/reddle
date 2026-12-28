import CryptoKit
import Foundation

/// All reads and writes go through here, from both the app and the CLI.
public final class Store {
  public let home: URL
  public let db: Database
  /// Things the agent should hear about, though they did not stop anything.
  public var notices: [String] = []

  public static var defaultHome: URL {
    if let p = ProcessInfo.processInfo.environment["REDDLE_HOME"], !p.isEmpty {
      return URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
    }
    return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".reddle")
  }

  public var mediaDir: URL { home.appendingPathComponent("media") }
  /// Small copies the Mac makes for the phone, named "<capture>-<width>.jpg".
  public var smallDir: URL { home.appendingPathComponent("small") }
  public var handoffDir: URL { home.appendingPathComponent("handoffs") }
  public var backupDir: URL { home.appendingPathComponent("backups") }

  /// Never open one `readOnly` beside a normal one in the same process. SQLite then fails some of the writes with "disk I/O error".
  public init(home: URL = Store.defaultHome, readOnly: Bool = false) throws {
    self.home = home
    let path = home.appendingPathComponent("reddle.sqlite").path
    if readOnly {
      guard FileManager.default.fileExists(atPath: path) else {
        throw ReddleError("There is no Reddle database at \(path) yet. Add something first, for example: reddle new project \"My app\"")
      }
      db = try Database(path: path, readOnly: true)
      return
    }
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    db = try Database(path: path)
    try migrate()
  }

  private func migrate() throws {
    func current() throws -> Int64 { try db.query("PRAGMA user_version").first?.values.first?.int ?? 0 }
    let found = try current()
    if found == schemaVersion { return }
    if found > 0, found < schemaVersion {
      if !db.canWrite { return }  // an agent's sandbox can still read, newer fields are just empty
      try backup("before-update")
    }
    try db.transaction {
      let v = try current()  // another process may have won the race
      if v > schemaVersion { throw ReddleError("This database was made by a newer Reddle. Update the app and the CLI.") }
      if v == 0 { try db.script(schemaSQL) }
      if v == 1 { try db.run("ALTER TABLE version ADD COLUMN places TEXT NOT NULL DEFAULT '[]'") }
      if v > 0, v < 4 { for t in Store.deletable { try db.run("ALTER TABLE \(t) ADD COLUMN deleted_at INTEGER") } }
      if v == 1 || v == 2 { for c in ["time_end", "time_mark"] { try db.run("ALTER TABLE note ADD COLUMN \(c) REAL") } }
      if v > 0, v < 5 { try db.script(arrivedSQL) }
      try db.run("PRAGMA user_version = \(schemaVersion)")
    }
  }

  // MARK: ids

  static let tables: [Character: String] = [
    "p": "project", "v": "version", "f": "flow", "s": "screen", "c": "capture", "l": "link", "n": "note", "r": "reply", "h": "handoff",
  ]

  public static func parse(_ ref: String) -> (table: String, id: Int64)? {
    guard let f = ref.lowercased().first, let t = tables[f], let n = Int64(ref.dropFirst()), n > 0 else { return nil }
    return (t, n)
  }

  func num(_ ref: String?, _ table: String) throws -> Int64? {
    guard let ref else { return nil }
    guard let p = Store.parse(ref), p.table == table else { throw ReddleError("\(ref) is not a \(table) id") }
    return p.id
  }

  func must(_ ref: String, _ table: String) throws -> Int64 {
    let n = try num(ref, table)!
    guard try !db.query("SELECT 1 FROM \(table) WHERE id = ?", [n]).isEmpty else { throw ReddleError("There is no \(table) \(ref)") }
    return n
  }

  // MARK: row mapping

  static func json<T: Decodable>(_ s: String, _ fallback: T) -> T {
    (try? JSONDecoder().decode(T.self, from: Data(s.utf8))) ?? fallback
  }
  static func text<T: Encodable>(_ v: T) -> String {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(data: (try? e.encode(v)) ?? Data("null".utf8), encoding: .utf8)!
  }

  func project(_ r: Row) -> Project {
    Project(
      id: "p\(r.i("id"))", slug: Store.bare(r.s("slug")), name: r.s("name"), description: r.s("description"), sort: r.d("sort"),
      createdAt: r.i("created_at"), updatedAt: r.i("updated_at"), archivedAt: r.io("archived_at"), deletedAt: r.io("deleted_at"))
  }
  func version(_ r: Row) -> Version {
    Version(
      id: "v\(r.i("id"))", projectId: "p\(r.i("project_id"))", name: Store.bare(r.s("name")), description: r.s("description"), sort: r.d("sort"),
      createdAt: r.i("created_at"), updatedAt: r.i("updated_at"), archivedAt: r.io("archived_at"), deletedAt: r.io("deleted_at"), places: Store.json(r.s("places"), []))
  }
  func flow(_ r: Row) -> Flow {
    Flow(
      id: "f\(r.i("id"))", versionId: "v\(r.i("version_id"))", key: Store.bare(r.s("key")), name: r.s("name"), description: r.s("description"),
      sort: r.d("sort"), createdAt: r.i("created_at"), updatedAt: r.i("updated_at"), archivedAt: r.io("archived_at"), deletedAt: r.io("deleted_at"))
  }
  func capture(_ r: Row) -> Capture {
    Capture(
      id: "c\(r.i("id"))", screenId: "s\(r.i("screen_id"))", kind: CaptureKind(rawValue: r.s("kind")) ?? .image,
      file: mediaDir.appendingPathComponent(r.s("file")).path, label: r.s("label"), width: Int(r.i("width")), height: Int(r.i("height")),
      duration: r.dOpt("duration"), sha: r.s("sha"), elements: Store.json(r.s("elements"), []), sort: r.d("sort"), author: r.s("author"),
      createdAt: r.i("created_at"), archivedAt: r.io("archived_at"))
  }
  func screen(_ r: Row, _ captures: [Capture]) -> Screen {
    Screen(
      id: "s\(r.i("id"))", versionId: "v\(r.i("version_id"))", flowId: r.io("flow_id").map { "f\($0)" }, key: Store.bare(r.s("key")),
      kind: ScreenKind(rawValue: r.s("kind")) ?? .screen, title: r.s("title"), state: r.s("state"), description: r.s("description"),
      device: r.s("device"), source: r.s("source"), tags: Store.json(r.s("tags"), []), sort: r.d("sort"), x: r.dOpt("x"), y: r.dOpt("y"),
      verdict: Verdict(rawValue: r.s("verdict")) ?? .unreviewed, verdictAt: r.io("verdict_at"), createdAt: r.i("created_at"),
      updatedAt: r.i("updated_at"), archivedAt: r.io("archived_at"), deletedAt: r.io("deleted_at"), captures: captures)
  }
  func link(_ r: Row) -> ScreenLink {
    ScreenLink(
      id: "l\(r.i("id"))", versionId: "v\(r.i("version_id"))", fromId: "s\(r.i("from_id"))", toId: "s\(r.i("to_id"))", label: r.s("label"),
      createdAt: r.i("created_at"), updatedAt: r.i("updated_at"), archivedAt: r.io("archived_at"))
  }
  func note(_ r: Row, _ replies: [Reply]) -> Note {
    Note(
      id: "n\(r.i("id"))", versionId: "v\(r.i("version_id"))", target: NoteTarget(rawValue: r.s("target")) ?? .screen,
      screenId: r.io("screen_id").map { "s\($0)" }, flowId: r.io("flow_id").map { "f\($0)" }, linkId: r.io("link_id").map { "l\($0)" },
      captureId: r.io("capture_id").map { "c\($0)" }, fixCaptureId: r.io("fix_capture_id").map { "c\($0)" }, body: r.s("body"),
      marks: Store.json(r.s("marks"), []), time: r.dOpt("time"), until: r.dOpt("time_end"), markedAt: r.dOpt("time_mark"), status: NoteStatus(rawValue: r.s("status")) ?? .open, author: r.s("author"),
      assignee: r.s("assignee"), createdAt: r.i("created_at"), updatedAt: r.i("updated_at"), reviewerAt: r.i("reviewer_at"),
      handedOffAt: r.io("handed_off_at"), archivedAt: r.io("archived_at"), replies: replies)
  }
  func reply(_ r: Row) -> Reply {
    Reply(id: "r\(r.i("id"))", noteId: "n\(r.i("note_id"))", author: r.s("author"), body: r.s("body"), createdAt: r.i("created_at"))
  }
  func handoff(_ r: Row) -> Handoff {
    Handoff(
      id: "h\(r.i("id"))", versionId: "v\(r.i("version_id"))", scope: r.s("scope"), noteIds: Store.json(r.s("note_ids"), []),
      dir: r.s("dir"), author: r.s("author"), createdAt: r.i("created_at"))
  }

  // MARK: reading

  private func live(_ archived: Bool) -> String { archived ? "1" : "archived_at IS NULL" }

  public func projects(archived: Bool = false) throws -> [Project] {
    try db.query("SELECT * FROM project WHERE \(live(archived)) ORDER BY sort, id").map(project)
  }
  public func versions(of projectId: String, archived: Bool = false) throws -> [Version] {
    try db.query("SELECT * FROM version WHERE project_id = ? AND \(live(archived)) ORDER BY sort DESC, id DESC", [num(projectId, "project")])
      .map(version)
  }
  public func getProject(_ id: String) throws -> Project? {
    try db.query("SELECT * FROM project WHERE id = ?", [num(id, "project")]).first.map(project)
  }
  public func getVersion(_ id: String) throws -> Version? {
    try db.query("SELECT * FROM version WHERE id = ?", [num(id, "version")]).first.map(version)
  }
  public func getFlow(_ id: String) throws -> Flow? { try db.query("SELECT * FROM flow WHERE id = ?", [num(id, "flow")]).first.map(flow) }
  public func getLink(_ id: String) throws -> ScreenLink? { try db.query("SELECT * FROM link WHERE id = ?", [num(id, "link")]).first.map(link) }
  public func getCapture(_ id: String) throws -> Capture? {
    try db.query("SELECT * FROM capture WHERE id = ?", [num(id, "capture")]).first.map(capture)
  }
  public func getScreen(_ id: String) throws -> Screen? {
    guard let r = try db.query("SELECT * FROM screen WHERE id = ?", [num(id, "screen")]).first else { return nil }
    let caps = try db.query("SELECT * FROM capture WHERE screen_id = ? AND archived_at IS NULL ORDER BY sort, id", [r.i("id")]).map(capture)
    return screen(r, caps)
  }
  public func getNote(_ id: String) throws -> Note? {
    guard let r = try db.query("SELECT * FROM note WHERE id = ?", [num(id, "note")]).first else { return nil }
    return note(r, try db.query("SELECT * FROM reply WHERE note_id = ? ORDER BY id", [r.i("id")]).map(reply))
  }
  public func getHandoff(_ id: String) throws -> Handoff? {
    try db.query("SELECT * FROM handoff WHERE id = ?", [num(id, "handoff")]).first.map(handoff)
  }

  public func workspace(_ versionId: String, archived: Bool = false) throws -> Workspace {
    guard let ver = try getVersion(versionId), let proj = try getProject(ver.projectId) else { throw ReddleError("There is no version \(versionId)") }
    let vid = try num(versionId, "version")
    let on = live(archived)
    let flows = try db.query("SELECT * FROM flow WHERE version_id = ? AND \(on) ORDER BY sort, id", [vid]).map(flow)
    var caps: [Int64: [Capture]] = [:]
    for r in try db.query(
      "SELECT c.* FROM capture c JOIN screen s ON s.id = c.screen_id WHERE s.version_id = ? AND c.archived_at IS NULL ORDER BY c.sort, c.id", [vid])
    {
      caps[r.i("screen_id"), default: []].append(capture(r))
    }
    let rank = Dictionary(uniqueKeysWithValues: flows.enumerated().map { ($1.id, $0) })
    let screens = try db.query("SELECT * FROM screen WHERE version_id = ? AND \(on) ORDER BY sort, id", [vid])
      .map { screen($0, caps[$0.i("id")] ?? []) }
      .map { s in  // a screen whose flow was archived still shows, just without the flow
        var s = s
        if let f = s.flowId, rank[f] == nil { s.flowId = nil }
        return s
      }
      .enumerated()
      .sorted { a, b in
        let ra = a.element.flowId.flatMap { rank[$0] } ?? Int.max, rb = b.element.flowId.flatMap { rank[$0] } ?? Int.max
        return ra != rb ? ra < rb : a.offset < b.offset
      }
      .map(\.element)
    let ids = Set(screens.map(\.id)), flowIds = Set(flows.map(\.id))
    let links = try db.query("SELECT * FROM link WHERE version_id = ? AND \(on) ORDER BY id", [vid]).map(link)
      .filter { ids.contains($0.fromId) && ids.contains($0.toId) }
    let linkIds = Set(links.map(\.id))
    let notes = try notes(where: "n.version_id = ? AND \(archived ? "1" : "n.archived_at IS NULL")", [vid]).filter { n in
      switch n.target {
      case .screen: n.screenId.map(ids.contains) ?? false
      case .flow: n.flowId.map(flowIds.contains) ?? false
      case .link: n.linkId.map(linkIds.contains) ?? false
      case .version: true
      }
    }
    let last = try db.query("SELECT * FROM handoff WHERE version_id = ? ORDER BY id DESC LIMIT 1", [vid]).first.map(handoff)
    return Workspace(project: proj, version: ver, flows: flows, screens: screens, links: links, notes: notes, lastHandoff: last)
  }

  public func notes(where clause: String, _ args: [SQLBindable?] = []) throws -> [Note] {
    var replies: [Int64: [Reply]] = [:]
    for r in try db.query("SELECT r.* FROM reply r JOIN note n ON n.id = r.note_id WHERE \(clause) ORDER BY r.id", args) {
      replies[r.i("note_id"), default: []].append(reply(r))
    }
    return try db.query("SELECT n.* FROM note n WHERE \(clause) ORDER BY n.id", args).map { note($0, replies[$0.i("id")] ?? []) }
  }

  public func library(archived: Bool = false) throws -> [ProjectSummary] {
    var out: [ProjectSummary] = []
    for p in try projects(archived: archived) {
      var versions: [VersionSummary] = []
      for v in try self.versions(of: p.id, archived: archived) {
        let vid = try num(v.id, "version")
        let s = try db.query(
          """
          SELECT COUNT(*) total, SUM(verdict != 'unreviewed') reviewed, SUM(verdict = 'needs_work') needs, MAX(updated_at) at
          FROM screen WHERE version_id = ? AND archived_at IS NULL AND kind = 'screen'
          """, [vid])[0]
        let n = try db.query(
          """
          SELECT SUM(status='open') open, SUM(status='in_progress') prog, SUM(status='resolved') res, SUM(status='closed') closed,
            SUM(status IN ('open','in_progress') AND reviewer_at > COALESCE(handed_off_at, 0)) changed, MAX(updated_at) at
          FROM note n WHERE version_id = ? AND archived_at IS NULL
            AND (screen_id IS NULL OR EXISTS (SELECT 1 FROM screen s WHERE s.id = n.screen_id AND s.archived_at IS NULL))
            AND (flow_id IS NULL OR EXISTS (SELECT 1 FROM flow f WHERE f.id = n.flow_id AND f.archived_at IS NULL))
            AND (link_id IS NULL OR EXISTS (SELECT 1 FROM link l JOIN screen a ON a.id = l.from_id JOIN screen b ON b.id = l.to_id
              WHERE l.id = n.link_id AND l.archived_at IS NULL AND a.archived_at IS NULL AND b.archived_at IS NULL))
          """, [vid])[0]
        let covers = try db.query(
          """
          SELECT c.* FROM screen s JOIN capture c ON c.id = (
            SELECT id FROM capture WHERE screen_id = s.id AND archived_at IS NULL ORDER BY sort DESC, id DESC LIMIT 1)
          LEFT JOIN flow f ON f.id = s.flow_id
          WHERE s.version_id = ? AND s.archived_at IS NULL ORDER BY f.sort IS NULL, f.sort, s.sort, s.id LIMIT 5
          """, [vid]
        ).map(capture)
        versions.append(
          VersionSummary(
            version: v, screens: Int(s.i("total")), reviewed: Int(s.i("reviewed")), needsWork: Int(s.i("needs")), open: Int(n.i("open")),
            inProgress: Int(n.i("prog")), resolved: Int(n.i("res")), closed: Int(n.i("closed")), changed: Int(n.i("changed")),
            lastActivity: max(v.updatedAt, s.i("at"), n.i("at")), covers: covers))
      }
      out.append(ProjectSummary(project: p, versions: versions, lastActivity: max(p.updatedAt, versions.map(\.lastActivity).max() ?? 0)))
    }
    return out.sorted { $0.lastActivity > $1.lastActivity }
  }

  // MARK: finding by name

  /// Accepts an id, a slug or a name.
  public func findProject(_ name: String) throws -> Project? {
    if let p = Store.parse(name), p.table == "project", let hit = try getProject(name.lowercased()) { return hit }
    // The name comes before the slug, which a renamed project keeps.
    return try db.query("SELECT * FROM project WHERE slug = ?1 OR name = ?2 COLLATE NOCASE ORDER BY archived_at IS NOT NULL, name = ?2 COLLATE NOCASE DESC", [slugify(name), name])
      .map(project).first { $0.deletedAt == nil }
  }
  public func findVersion(_ project: Project, _ name: String) throws -> Version? {
    if let p = Store.parse(name), p.table == "version", let hit = try getVersion(name.lowercased()), hit.projectId == project.id { return hit }
    return try db.query("SELECT * FROM version WHERE project_id = ? AND name = ? COLLATE NOCASE LIMIT 1", [num(project.id, "project"), name])
      .first.map(version)
  }
  public func findFlow(_ versionId: String, _ name: String) throws -> Flow? {
    if let p = Store.parse(name), p.table == "flow", let hit = try getFlow(name.lowercased()), hit.versionId == versionId { return hit }
    return try db.query(
      "SELECT * FROM flow WHERE version_id = ? AND (key = ? OR name = ? COLLATE NOCASE)", [num(versionId, "version"), slugify(name), name]
    ).map(flow).first { $0.deletedAt == nil }
  }
  public func findScreen(_ versionId: String, _ name: String) throws -> Screen? {
    if let p = Store.parse(name), p.table == "screen", let hit = try getScreen(name.lowercased()), hit.versionId == versionId { return hit }
    guard
      let r = try db.query("SELECT id FROM screen WHERE version_id = ? AND (key = ? OR key = ?)", [num(versionId, "version"), name, slugify(name)]).first
    else { return nil }
    return try getScreen("s\(r.i("id"))")
  }

  // MARK: creating

  func nextSort(_ table: String, _ parent: String, _ id: Int64?) throws -> Double {
    try (db.query("SELECT MAX(sort) m FROM \(table) WHERE \(parent) IS ?", [id])[0].dOpt("m") ?? 0) + 1
  }

  @discardableResult
  public func ensureProject(_ name: String, description: String? = nil) throws -> Project {
    if let p = try findProject(name) {
      try checkPresent(p.id)
      if p.archivedAt != nil { try setArchived(p.id, false) }
      if let description { try edit(p.id, ["description": description]) }
      return try getProject(p.id)!
    }
    let slug = slugify(name)
    guard !slug.isEmpty else { throw ReddleError("A project needs a name with letters or numbers in it") }
    let t = nowMs()
    let id = try db.insert(
      "INSERT INTO project (slug, name, description, sort, created_at, updated_at) VALUES (?,?,?,?,?,?)",
      [slug, name, description ?? "", Double(t), t, t])
    return try getProject("p\(id)")!
  }

  @discardableResult
  public func ensureVersion(_ project: Project, _ name: String, description: String? = nil, from place: Place? = nil, join: Bool = false) throws -> Version {
    if let v = try findVersion(project, name) {
      try checkPresent(v.id)
      if let n = try enter(v.id, from: place, join: join) { notices.append(n) }
      if v.archivedAt != nil { try setArchived(v.id, false) }
      if let description { try edit(v.id, ["description": description]) }
      return try getVersion(v.id)!
    }
    guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw ReddleError("A version needs a name or number") }
    let t = nowMs(), pid = try num(project.id, "project")
    let id = try db.insert(
      "INSERT INTO version (project_id, name, description, sort, created_at, updated_at, places) VALUES (?,?,?,?,?,?,?)",
      [pid, name, description ?? "", nextSort("version", "project_id", pid), t, t, Store.text(place.map { [$0] } ?? [])])
    return try getVersion("v\(id)")!
  }

  @discardableResult
  public func ensureFlow(_ versionId: String, _ name: String, key: String? = nil, description: String? = nil) throws -> Flow {
    if let f = try findFlow(versionId, key ?? name) {
      try checkPresent(f.id)
      if f.archivedAt != nil { try setArchived(f.id, false) }
      var changes: [String: String] = [:]
      if key != nil { changes["name"] = name }
      if let description { changes["description"] = description }
      if !changes.isEmpty { try edit(f.id, changes) }
      return try getFlow(f.id)!
    }
    let t = nowMs(), vid = try must(versionId, "version")
    let id = try db.insert(
      "INSERT INTO flow (version_id, key, name, description, sort, created_at, updated_at) VALUES (?,?,?,?,?,?,?)",
      [vid, slugify(key ?? name), name, description ?? "", nextSort("flow", "version_id", vid), t, t])
    return try getFlow("f\(id)")!
  }

  public struct ScreenSpec {
    public var key: String?
    public var title: String?
    public var kind: ScreenKind?
    public var state, description, device, source: String?
    public var tags: [String]?
    public var flowId: String?
    public var x, y: Double?
    public init() {}
  }

  /// Creates the screen, or updates it when the key already exists in this version.
  @discardableResult
  public func upsertScreen(_ versionId: String, _ spec: ScreenSpec) throws -> (screen: Screen, created: Bool) {
    let vid = try must(versionId, "version")
    let base = [spec.title, spec.state].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    let key = spec.key.map { $0.trimmingCharacters(in: .whitespaces) } ?? slugify(base)
    guard !key.isEmpty else { throw ReddleError("A screen needs a title or a key") }
    if let s = try findScreen(versionId, key) {
      try checkPresent(s.id)
      if s.archivedAt != nil { try setArchived(s.id, false) }
      var c: [String: String] = [:]
      if let v = spec.title { c["title"] = v }
      if let v = spec.kind { c["kind"] = v.rawValue }
      if let v = spec.state { c["state"] = v }
      if let v = spec.description { c["description"] = v }
      if let v = spec.device { c["device"] = v }
      if let v = spec.source { c["source"] = v }
      if let v = spec.tags { c["tags"] = v.joined(separator: ",") }
      if let v = spec.x { c["x"] = "\(v)" }
      if let v = spec.y { c["y"] = "\(v)" }
      if let v = spec.flowId, v != s.flowId { c["flow"] = v }
      if !c.isEmpty { try edit(s.id, c) }
      return (try getScreen(s.id)!, false)
    }
    let t = nowMs(), fid = try num(spec.flowId, "flow")
    let id = try db.insert(
      """
      INSERT INTO screen (version_id, flow_id, key, kind, title, state, description, device, source, tags, sort, x, y, created_at, updated_at)
      VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      """,
      [
        vid, fid, key, (spec.kind ?? .screen).rawValue, spec.title ?? key, spec.state ?? "", spec.description ?? "", spec.device ?? "",
        spec.source ?? "", Store.text(spec.tags ?? []),
        try (db.query("SELECT MAX(sort) m FROM screen WHERE version_id = ?", [vid])[0].dOpt("m") ?? 0) + 1, spec.x, spec.y, t, t,
      ])
    return (try getScreen("s\(id)")!, true)
  }

  /// Adds an image or video to a screen. The newest capture is "after". Returns nil when it is identical to the current one.
  @discardableResult
  public func addCapture(_ screenId: String, file: URL, label: String = "", author: String = "", elements: [Element]? = nil) throws -> Capture? {
    let sid = try must(screenId, "screen")
    let stored = try storeMedia(file)
    if let last = try getScreen(screenId)?.latest, last.sha == stored.sha {
      if let elements { try db.run("UPDATE capture SET elements = ? WHERE id = ?", [Store.text(elements), num(last.id, "capture")]) }
      return nil
    }
    let t = nowMs()
    let id = try db.transaction {
      if !FileManager.default.fileExists(atPath: mediaDir.appendingPathComponent(stored.file).path) { _ = try storeMedia(file) }  // someone just deleted the same picture for good
      let id = try db.insert(
        "INSERT INTO capture (screen_id, kind, file, label, width, height, duration, sha, elements, sort, author, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
        [
          sid, stored.kind.rawValue, stored.file, label, stored.width, stored.height, stored.duration, stored.sha, Store.text(elements ?? []),
          nextSort("capture", "screen_id", sid), Store.signature(author), t,
        ])
      // New pixels need a fresh look.
      try db.run("UPDATE screen SET verdict = 'unreviewed', verdict_at = NULL, updated_at = ? WHERE id = ?", [t, sid])
      return id
    }
    return try getCapture("c\(id)")
  }

  struct Stored { var file, sha: String; var kind: CaptureKind; var width, height: Int; var duration: Double? }

  /// Copies the file first, then checks and hashes the copy, so what was checked is what is kept.
  private func storeMedia(_ given: URL) throws -> Stored {
    let url = given.resolvingSymlinksInPath()
    guard FileManager.default.fileExists(atPath: url.path) else { throw ReddleError("There is no file at \(given.path)") }
    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw ReddleError("\(given.path) is not a file") }
    let ext = slugify(url.pathExtension)
    try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
    let tmp = mediaDir.appendingPathComponent(".\(UUID().uuidString).\(ext)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try FileManager.default.copyItem(at: url, to: tmp)
    let info: Media.Info
    do { info = try Media.probe(tmp) } catch let e as ReddleError {
      throw ReddleError(e.message.replacingOccurrences(of: tmp.lastPathComponent, with: given.lastPathComponent))
    }
    let sha = SHA256.hash(data: try Data(contentsOf: tmp, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    let name = "\(sha.prefix(2))/\(sha.prefix(24)).\(ext)"
    let dest = mediaDir.appendingPathComponent(name)
    if !FileManager.default.fileExists(atPath: dest.path) {
      try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      if Darwin.rename(tmp.path, dest.path) != 0 { throw ReddleError("Could not store \(given.path)") }
    }
    return Stored(file: name, sha: sha, kind: info.kind, width: info.width, height: info.height, duration: info.duration)
  }

  @discardableResult
  public func addLink(_ versionId: String, from: String, to: String, label: String = "") throws -> ScreenLink {
    let vid = try must(versionId, "version"), a = try must(from, "screen"), b = try must(to, "screen")
    let t = nowMs()
    if let r = try db.query("SELECT * FROM link WHERE from_id = ? AND to_id = ? AND (label = ? OR label = '')", [a, b, label]).first {
      try db.run("UPDATE link SET label = ?, archived_at = NULL, updated_at = ? WHERE id = ?", [label.isEmpty ? r.s("label") : label, t, r.i("id")])
      return try getLink("l\(r.i("id"))")!
    }
    let id = try db.insert(
      "INSERT INTO link (version_id, from_id, to_id, label, created_at, updated_at) VALUES (?,?,?,?,?,?)", [vid, a, b, label, t, t])
    return try getLink("l\(id)")!
  }

  /// Starts a version from an existing one: same flows, screens and links, with the current captures as "before".
  public func copyVersion(_ sourceId: String, as name: String, in project: Project, from place: Place? = nil) throws -> Version {
    if try findVersion(project, name) != nil { throw ReddleError("\(project.name) already has a version called \(name)") }
    let src = try workspace(sourceId)
    return try db.transaction {
      let v = try ensureVersion(project, name, from: place)
      var flowMap: [String: String] = [:], screenMap: [String: String] = [:]
      for f in src.flows { flowMap[f.id] = try ensureFlow(v.id, f.name, key: f.key, description: f.description).id }
      for s in src.screens {
        var spec = ScreenSpec()
        (spec.key, spec.title, spec.kind, spec.state) = (s.key, s.title, s.kind, s.state)
        (spec.description, spec.device, spec.source, spec.tags) = (s.description, s.device, s.source, s.tags)
        (spec.flowId, spec.x, spec.y) = (s.flowId.flatMap { flowMap[$0] }, s.x, s.y)
        let made = try upsertScreen(v.id, spec).screen
        screenMap[s.id] = made.id
        if let c = s.latest {
          try db.run(
            """
            INSERT INTO capture (screen_id, kind, file, label, width, height, duration, sha, elements, ocr, sort, author, created_at)
            SELECT ?, kind, file, ?, width, height, duration, sha, elements, ocr, 1, author, created_at FROM capture WHERE id = ?
            """, [num(made.id, "screen"), src.version.name, num(c.id, "capture")])
        }
      }
      for l in src.links { try addLink(v.id, from: screenMap[l.fromId]!, to: screenMap[l.toId]!, label: l.label) }
      return v
    }
  }

  // MARK: editing

  static let editable: [String: Set<String>] = [
    "project": ["name", "slug", "description", "sort"],
    "version": ["name", "description", "sort"],
    "flow": ["name", "key", "description", "sort"],
    "screen": ["title", "key", "kind", "state", "description", "device", "source", "tags", "sort", "x", "y", "verdict", "flow"],
    "capture": ["label", "sort"],
    "link": ["label"],
    "note": ["body", "status", "assignee"],
  ]

  /// Sets fields on any record. "none" clears flow, x and y.
  public func edit(_ ref: String, _ fields: [String: String]) throws {
    guard let (table, id) = Store.parse(ref), let allowed = Store.editable[table] else { throw ReddleError("\(ref) cannot be edited") }
    _ = try must(ref, table)
    if Store.deletable.contains(table) { try checkPresent(ref) }
    if table == "note", fields["body"] != nil, try getNote(ref)?.author == "reviewer" {
      // A rewritten note would still look like the reviewer's own words.
      throw ReddleError("\(ref) is in the reviewer's words, so its text can't be edited here. Use: reddle reply \(ref) \"...\"")
    }
    let t = nowMs()
    try db.transaction {
      for (field, value) in fields.sorted(by: { $0.key < $1.key }) {
        guard allowed.contains(field) else {
          throw ReddleError("A \(table) has no field \"\(field)\". It has: \(allowed.sorted().joined(separator: ", "))")
        }
        let clear = value == "none" || value.isEmpty
        switch field {
        case "flow":
          var fid: Int64?
          if !clear {
            let vid = "v\(try db.query("SELECT version_id FROM screen WHERE id = ?", [id])[0].i("version_id"))"
            guard let f = try findFlow(vid, value) else { throw ReddleError("There is no flow \"\(value)\" in this version") }
            fid = try num(f.id, "flow")
          }
          try db.run("UPDATE screen SET flow_id = ? WHERE id = ?", [fid, id])
        case "sort", "x", "y":
          if clear, field != "sort" { try db.run("UPDATE \(table) SET \(field) = NULL WHERE id = ?", [id]); continue }
          guard let n = Double(value) else { throw ReddleError("\(field) must be a number") }
          try db.run("UPDATE \(table) SET \(field) = ? WHERE id = ?", [n, id])
        case "slug":
          // Handoff folders are named after it.
          let slug = slugify(value)
          guard !slug.isEmpty else { throw ReddleError("slug needs letters or numbers in it") }
          try db.run("UPDATE project SET slug = ? WHERE id = ?", [slug, id])
        case "tags":
          let tags = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
          try db.run("UPDATE screen SET tags = ? WHERE id = ?", [Store.text(tags), id])
        case "verdict":
          guard let v = Verdict(rawValue: value) else { throw ReddleError("verdict is one of: unreviewed, good, needs_work") }
          try db.run("UPDATE screen SET verdict = ?, verdict_at = ? WHERE id = ?", [v.rawValue, v == .unreviewed ? nil : t, id])
        case "assignee":
          try db.run("UPDATE note SET assignee = ? WHERE id = ?", [clear ? "" : Store.agent(value), id])
        case "status":
          guard let s = NoteStatus(rawValue: value) else { throw ReddleError("status is one of: open, in_progress, resolved, closed") }
          try db.run("UPDATE note SET status = ? WHERE id = ?", [s.rawValue, id])
        case "kind":
          guard ScreenKind(rawValue: value) != nil else { throw ReddleError("kind is one of: screen, step, decision") }
          try db.run("UPDATE screen SET kind = ? WHERE id = ?", [value, id])
        default:
          try db.run("UPDATE \(table) SET \(field) = ? WHERE id = ?", [value, id])
        }
      }
      if table != "capture" { try db.run("UPDATE \(table) SET updated_at = ? WHERE id = ?", [t, id]) }
    }
  }

  /// Puts screens into a flow and position. Both are optional.
  public func moveScreens(_ ids: [String], toFlow flowId: String?? = nil, after: String? = nil, before: String? = nil) throws {
    guard let first = ids.first, let s0 = try getScreen(first) else { throw ReddleError("Which screens?") }
    try db.transaction {
      if case .some(let f) = flowId { for id in ids { try edit(id, ["flow": f ?? "none"]) } }
      if after == nil && before == nil { return }
      let anchor = (after ?? before)!
      let order = try workspace(s0.versionId).screens.map(\.id).filter { !ids.contains($0) }
      guard let at = order.firstIndex(of: anchor) else { throw ReddleError("\(anchor) is not in this version") }
      var next = order
      next.insert(contentsOf: ids, at: after != nil ? at + 1 : at)
      for (i, id) in next.enumerated() { try db.run("UPDATE screen SET sort = ? WHERE id = ?", [Double(i + 1), num(id, "screen")]) }
    }
  }

  public func setArchived(_ ref: String, _ on: Bool) throws {
    guard let (table, id) = Store.parse(ref), !["reply", "handoff"].contains(table) else { throw ReddleError("\(ref) cannot be archived") }
    _ = try must(ref, table)
    if Store.deletable.contains(table), try deleted(ref) != nil {
      if !on { try putBack(ref) }
      return
    }
    let t = nowMs()
    try db.run("UPDATE \(table) SET archived_at = ? WHERE id = ?", [on ? t : nil, id])
    if table != "capture" { try db.run("UPDATE \(table) SET updated_at = ? WHERE id = ?", [t, id]) }
  }

  /// Permanent. The CLI takes a backup first.
  public func remove(_ ref: String) throws {
    guard let (table, id) = Store.parse(ref) else { throw ReddleError("\(ref) is not an id") }
    _ = try must(ref, table)
    try db.run("DELETE FROM \(table) WHERE id = ?", [id])
  }

  public struct TidyResult { public var notes: [String]; public var screens: [String] }

  /// Archives closed notes, and optionally screens that look good and have nothing left to do.
  public func tidy(versionIds: [String], screens: Bool, dryRun: Bool = false) throws -> TidyResult {
    var out = TidyResult(notes: [], screens: [])
    try db.transaction {
      for v in versionIds {
        let ws = try workspace(v)
        let closed = ws.notes.filter { $0.status == .closed }.map(\.id)
        out.notes += closed
        if screens {
          let busy = Set(ws.notes.filter { $0.status != .closed }.compactMap(\.screenId))
          out.screens += ws.screens.filter { $0.kind == .screen && $0.verdict == .good && !busy.contains($0.id) }.map(\.id)
        }
      }
      if !dryRun { for id in out.notes + out.screens { try setArchived(id, true) } }
    }
    return out
  }

  // MARK: reviewer actions (the app)

  /// What a clear took away, so it can be put back.
  public struct Cleared: Equatable, Sendable {
    public var notes: [String] = []
    /// Screens that needed work only because of those notes.
    public var screens: [String] = []
    public init() {}
  }

  /// The reviewer's own notes on one screen, or in whole versions. What agents wrote stays theirs.
  public func reviewerNotes(screen: String? = nil, versions: [String]) throws -> [Note] {
    try versions.flatMap { try workspace($0).notes }.filter { $0.author == "reviewer" && !$0.isEmpty && (screen == nil || $0.screenId == screen) }
  }

  /// Archives these notes. A screen that needed work because of them, and has nothing else to fix, is back to not reviewed.
  public func clearNotes(_ ids: [String]) throws -> Cleared {
    var out = Cleared()
    try db.transaction {
      let gone = try ids.compactMap { try getNote($0) }.filter { $0.archivedAt == nil }, all = Set(gone.map(\.id))
      out.notes = gone.map(\.id)
      for id in out.notes { try setArchived(id, true) }
      for v in Set(gone.map(\.versionId)).sorted() {
        let ws = try workspace(v), on = Set(gone.filter { $0.versionId == v }.compactMap(\.screenId)), busy = Set(ws.notes.filter { $0.status != .closed && !all.contains($0.id) }.compactMap(\.screenId))
        out.screens += ws.screens.filter { $0.verdict == .needsWork && on.contains($0.id) && !busy.contains($0.id) }.map(\.id)
      }
      for id in out.screens { try setVerdict(id, .unreviewed) }
    }
    return out
  }

  /// Leaves a screen alone when it was judged again in the meantime.
  public func putBack(_ c: Cleared) throws {
    try db.transaction {
      for id in c.notes where try getNote(id) != nil { try setArchived(id, false) }
      for id in c.screens where try getScreen(id)?.verdict == .unreviewed { try setVerdict(id, .needsWork) }
    }
  }

  @discardableResult
  public func addNote(
    versionId: String, target: NoteTarget, screenId: String? = nil, flowId: String? = nil, linkId: String? = nil, captureId: String? = nil,
    body: String = "", marks: [Mark] = [], time: Double? = nil, until: Double? = nil, markedAt: Double? = nil, author: String = "reviewer"
  ) throws -> Note {
    let t = nowMs()
    let id = try db.insert(
      """
      INSERT INTO note (version_id, target, screen_id, flow_id, link_id, capture_id, body, marks, time, time_end, time_mark, author, created_at, updated_at, reviewer_at)
      VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      """,
      [
        must(versionId, "version"), target.rawValue, num(screenId, "screen"), num(flowId, "flow"), num(linkId, "link"), num(captureId, "capture"), body,
        Store.text(marks), time, Store.end(time, until), markedAt, Store.signature(author), t, t, t,
      ])
    return try getNote("n\(id)")!
  }

  /// A stretch ends after it starts. Anything else is a moment.
  static func end(_ from: Double?, _ to: Double?) -> Double? { if let from, let to, to > from { to } else { nil } }

  /// What part of a video a note is about: a moment, a stretch, or nil for the whole clip.
  public struct Span: Equatable, Sendable {
    public var from: Double
    public var to: Double?
    public init(_ from: Double, _ to: Double? = nil) { (self.from, self.to) = (from, Store.end(from, to)) }
  }

  public func setNote(_ id: String, body: String? = nil, marks: [Mark]? = nil, span: Span?? = nil, markedAt: Double?? = nil) throws {
    let n = try num(id, "note"), t = nowMs()
    try db.transaction {
      if let body { try db.run("UPDATE note SET body = ? WHERE id = ?", [body, n]) }
      if let marks { try db.run("UPDATE note SET marks = ? WHERE id = ?", [Store.text(marks), n]) }
      if case .some(let m) = markedAt { try db.run("UPDATE note SET time_mark = ? WHERE id = ?", [m, n]) }
      if case .some(let s) = span { try db.run("UPDATE note SET time = ?, time_end = ? WHERE id = ?", [s?.from, s?.to, n]) }
      try db.run("UPDATE note SET updated_at = ?, reviewer_at = ? WHERE id = ?", [t, t, n])
    }
  }

  public func setVerdict(_ screenId: String, _ v: Verdict) throws { try edit(screenId, ["verdict": v.rawValue]) }

  /// The reviewer accepts a fix.
  public func accept(_ noteId: String) throws { try edit(noteId, ["status": NoteStatus.closed.rawValue]) }

  /// The reviewer sends a note back, so it counts as changed for the next handoff.
  public func reopen(_ noteId: String, reply: String = "", author: String = "reviewer") throws {
    let t = nowMs(), n = try must(noteId, "note")
    try db.transaction {
      try db.run("UPDATE note SET status = 'open', assignee = '', updated_at = ?, reviewer_at = ? WHERE id = ?", [t, t, n])
      if !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try addReply(noteId, reply, author: author) }
    }
  }

  @discardableResult
  public func addReply(_ noteId: String, _ body: String, author: String) throws -> Reply {
    let t = nowMs(), n = try must(noteId, "note")
    let id = try db.insert("INSERT INTO reply (note_id, author, body, created_at) VALUES (?,?,?,?)", [n, Store.signature(author), body, t])
    try db.run("UPDATE note SET updated_at = ? WHERE id = ?", [t, n])
    if author == "reviewer" { try db.run("UPDATE note SET reviewer_at = ? WHERE id = ?", [t, n]) }
    return Reply(id: "r\(id)", noteId: noteId, author: Store.signature(author), body: body, createdAt: t)
  }

  // MARK: agent actions (the CLI)

  private func live(_ noteId: String) throws -> Note {
    guard let n = try getNote(noteId) else { throw ReddleError("There is no note \(noteId)") }
    if n.archivedAt != nil { throw ReddleError("\(noteId) was removed. There is nothing left to do on it.") }
    try checkPresent(noteId)
    return n
  }

  public func claim(_ noteId: String, by agent: String) throws {
    let n = try live(noteId)
    if n.status == .inProgress, !n.assignee.isEmpty, n.assignee != agent {
      throw ReddleError("\(noteId) is already taken by \(n.assignee). Use --force to take it over.")
    }
    if n.status == .closed { throw ReddleError("\(noteId) is closed. The reviewer already accepted it.") }
    try edit(noteId, ["status": NoteStatus.inProgress.rawValue, "assignee": agent])
  }

  public func resolve(_ noteId: String, by agent: String, message: String, after: URL? = nil) throws {
    let n = try live(noteId)
    if n.status == .closed { throw ReddleError("\(noteId) is closed. The reviewer already accepted it.") }
    try db.transaction {
      if let after {
        guard let sid = n.screenId else { throw ReddleError("\(noteId) is not on a screen, so it cannot take a capture. Use: reddle add") }
        _ = try addCapture(sid, file: after, author: agent)
      }
      // The latest capture shows the fix if it is newer than the one the note was drawn on.
      if let sid = n.screenId, let latest = try getScreen(sid)?.latest, latest.id != n.captureId {
        try db.run("UPDATE note SET fix_capture_id = ? WHERE id = ?", [num(latest.id, "capture"), num(noteId, "note")])
      }
      try edit(noteId, ["status": NoteStatus.resolved.rawValue, "assignee": agent])
      if !message.isEmpty { try addReply(noteId, message, author: agent) }
    }
  }

  // MARK: settings and safety

  /// Puts a backup back, bringing an older one up to date.
  public func restore(from url: URL) throws {
    // The iPhone may still hold changes for what was here. It has to find the same Reddle again, and a number it knows must never come to mean something new.
    let known = ["phone.library", "phone.key"].map { ($0, setting($0)) }, used = try db.query("SELECT name, seq FROM sqlite_sequence")
    try db.restore(from: url.path)
    try migrate()
    try db.transaction {
      for case (let k, let v?) in known { set(k, v) }
      for r in used {
        try db.run("UPDATE sqlite_sequence SET seq = max(seq, ?) WHERE name = ?", [r.i("seq"), r.s("name")])
        if db.changes == 0 { try db.run("INSERT INTO sqlite_sequence (name, seq) VALUES (?,?)", [r.s("name"), r.i("seq")]) }
      }
    }
  }

  /// A setting that is made up once and then stays, whoever asks first.
  public func lasting(_ key: String) -> String {
    let new = UUID().uuidString.lowercased()
    _ = try? db.query("INSERT INTO setting VALUES (?, ?) ON CONFLICT(key) DO NOTHING", [key, new])
    return setting(key) ?? new
  }

  public func setting(_ key: String) -> String? { (try? db.query("SELECT value FROM setting WHERE key = ?", [key]).first)?.s("value") }
  public func set(_ key: String, _ value: String?) {
    if let value {
      _ = try? db.query("INSERT INTO setting VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
    } else {
      _ = try? db.query("DELETE FROM setting WHERE key = ?", [key])
    }
  }

  @discardableResult
  public func backup(_ reason: String = "manual") throws -> URL {
    try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd-HHmmss-SSS"
    var url: URL { backupDir.appendingPathComponent("\(f.string(from: Date()))-\(slugify(reason)).sqlite") }
    var made = url
    do { try db.run("VACUUM INTO ?", [made.path]) } catch {
      // Two programs at the same moment want the same name.
      guard FileManager.default.fileExists(atPath: made.path) else { throw error }
      Thread.sleep(forTimeInterval: .random(in: 0.002...0.05))
      made = url
      try db.run("VACUUM INTO ?", [made.path])
    }
    let all = try backups()
    for old in all.dropFirst(30) { try? FileManager.default.removeItem(at: old) }
    return made
  }

  /// Newest first.
  public func backups() throws -> [URL] {
    guard FileManager.default.fileExists(atPath: backupDir.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "sqlite" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
  }

  /// Removes the small copies that go with a capture's file.
  public func dropSmall(of media: URL) {
    let name = media.deletingPathExtension().lastPathComponent + "-"
    for f in (try? FileManager.default.contentsOfDirectory(atPath: smallDir.path)) ?? [] where f.hasPrefix(name) { try? FileManager.default.removeItem(at: smallDir.appendingPathComponent(f)) }
  }

  /// Media files nothing in the database or in a backup points to.
  public func unusedMedia() throws -> [URL] {
    var used = Set(try db.query("SELECT DISTINCT file FROM capture").map { $0.s("file") })
    for b in try backups() {
      if let d = try? Database(path: b.path, readOnly: true), let rows = try? d.query("SELECT DISTINCT file FROM capture") {
        used.formUnion(rows.map { $0.s("file") })
      }
    }
    guard let walk = FileManager.default.enumerator(at: mediaDir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
    return walk.compactMap { $0 as? URL }.filter { url in
      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        && !used.contains("\(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)")
    }
  }
}
