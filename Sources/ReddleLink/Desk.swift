import Foundation
import Observation
import ReddleCore

/// Everything the phone knows: the last copy from the Mac, and what the reviewer did since that the Mac does not have yet.
/// What is on show is always the two together.
@MainActor @Observable public final class Desk {
  public enum Reach: Equatable, Sendable { case off, connecting, live, away(Away) }
  public struct Mac: Codable, Equatable, Sendable { public var id, name: String; public var origin: URL }

  /// Something that could not be done on the Mac. `text` is what the reviewer wrote, if anything.
  public struct Refusal: Codable, Identifiable, Equatable, Sendable { public var id, problem: String; public var text: String? }

  /// What this iPhone currently stores for offline review, across all Macs paired with it.
  public struct Storage: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
      case downloaded(captures: Int)
      case partial(saved: Int, total: Int)
      case previewsOnly(total: Int)
      case downloading(done: Int, total: Int)
      case paused(done: Int, total: Int, problem: String?)
      case updateAvailable(newCaptures: Int, saved: Int, total: Int)
    }

    public struct VersionItem: Identifiable, Equatable, Sendable {
      public var id: String { "\(macId):\(versionId)" }
      public var macId: String
      public var macName: String
      public var isCurrentMac: Bool
      public var projectId: String
      public var projectName: String
      public var versionId: String
      public var versionName: String
      public var place: String?
      public var lastActivity: Int64
      public var status: Status
      /// Distinct local bytes used by this version's files.
      public var bytes: Int64
      /// Bytes actually freed if only this version is removed.
      public var freedBytes: Int64
      /// Whether any local file of this version is shared with another kept version.
      public var hasSharedFiles: Bool
      /// Whether the reviewer explicitly downloaded this version (vs browsed cache).
      public var isExplicit: Bool
      public var isCurrent: Bool
      public var unsentCount: Int
      public var hasDrafts: Bool
      public var captureCount: Int
      public var mediaKeys: Set<String>
    }

    public struct ProjectGroup: Identifiable, Equatable, Sendable {
      public var id: String { "\(macId):\(projectId)" }
      public var macId: String
      public var macName: String
      public var isCurrentMac: Bool
      public var projectId: String
      public var projectName: String
      public var lastActivity: Int64
      /// Deduplicated bytes across all versions in this project.
      public var bytes: Int64
      /// Bytes actually freed if all versions in this project are removed.
      public var freedBytes: Int64
      public var hasSharedFiles: Bool
      public var versions: [VersionItem]
    }

    public var totalBytes: Int64
    public var availableBytes: Int64?
    public var currentMacName: String?
    public var projects: [ProjectGroup]
    public var otherMacProjects: [ProjectGroup]
    public var otherBytes: Int64
    public var hasSharedCaptures: Bool
    public var hasBrowsedCaptures: Bool
    public var allFreedBytes: Int64
    public var totalVersionCount: Int
    public var currentMacVersionCount: Int
  }

  /// State of a single version's local offline copy, for menus and buttons.
  public enum VersionDownloadState: Equatable, Sendable {
    case none
    case notDownloaded(hasLocalMedia: Bool)
    case downloading(done: Int, total: Int)
    case paused(done: Int, total: Int, problem: String?)
    case downloaded(captures: Int, isExplicit: Bool)
    case updateAvailable(newCaptures: Int, total: Int)
  }

  /// Outcome of removing local offline captures.
  public struct RemovalResult: Equatable, Sendable {
    public var freedBytes: Int64
    /// Relative file keys (`ab/1234.png`, `ab/1234-480.jpg`) actually deleted from disk.
    public var removedKeys: Set<String>
    /// `Capture.media` names whose files were actually deleted from disk.
    public var removedMedia: Set<String>
    public var failedFiles: Int
  }

  struct DownloadState: Codable, Equatable {
    /// Versions explicitly downloaded, storing the capture media set at last completion.
    var completed: [String: Set<String>] = [:]
    /// Versions whose local copy was removed while their workspace metadata remained on disk.
    var released: Set<String> = []
  }

  struct Waiting: Codable, Equatable {
    var change: Change
    var versionId: String
    /// To show a deleted note again before the Mac brings it back.
    var note: Note?
    /// It left once, so the Mac may have it even when no answer came. It must not change any more.
    var tried = false
  }

  public private(set) var reach = Reach.off
  public private(set) var mac: Mac?
  public private(set) var library: [ProjectSummary]?
  /// The version on show, with everything done on this phone in it.
  public private(set) var workspace: Workspace?
  public private(set) var refusals: [Refusal] = []
  public private(set) var lastSync: Date?
  /// How many changes the Mac does not have yet.
  public private(set) var unsent = 0
  /// The last write to this phone's storage failed.
  public private(set) var storageFailed = false
  /// The version on show is no longer on the Mac.
  public private(set) var versionGone = false
  public let files: Files

  @ObservationIgnored private var base: Workspace?
  @ObservationIgnored private var waiting: [Waiting] = []
  /// Numbers the Mac gave to notes made here.
  @ObservationIgnored private var numbers: [String: String] = [:]
  @ObservationIgnored private var downloads = DownloadState()
  /// Goes up whenever download ownership changes, so views observe it.
  public private(set) var downloadRevision = 0
  @ObservationIgnored private let home: URL
  @ObservationIgnored private var link: Link?
  @ObservationIgnored private var shownId: String?
  @ObservationIgnored private var tags: [String: String] = [:]
  @ObservationIgnored private var stale = true
  @ObservationIgnored private var hearing: Task<Void, Never>?
  @ObservationIgnored private var working: Task<Void, Never>?
  @ObservationIgnored private var soon: Task<Void, Never>?
  @ObservationIgnored private var tries = 0

  /// The version on show or the list changed.
  @ObservationIgnored var onChange: () -> Void = {}
  /// The Mac gave a note made here its number.
  @ObservationIgnored var onRenamed: (_ from: String, _ to: String) -> Void = { _, _ in }
  /// This phone goes over to another Mac. What belongs to the old one has to be stored before, and read again after.
  @ObservationIgnored var onLeave: () -> Void = {}
  @ObservationIgnored var onArrive: () -> Void = {}

  /// Seconds between tries when the Mac is away. It only tries while the app is open, so someone is waiting for it.
  @ObservationIgnored public var pauses: [Double] = [2, 5, 10, 15]

  public init(home: URL) {
    self.home = home
    files = Files(folder: home.appendingPathComponent("media"))
    files.onDownloadStart = { [weak self] ws in self?.downloadStarted(ws) }
    files.onDownloadFinished = { [weak self] ws in self?.downloadFinished(ws) }
    files.onFileSaved = { [weak self] key in self?.fileArrived(key) }
    try? FileManager.default.createDirectory(at: home.appendingPathComponent("versions"), withIntermediateDirectories: true)
    mac = load("mac")
    guard let mac else { return }
    link = Link(mac.origin, library: mac.id)
    files.link = link
    library = load("library")
    let kept: Kept? = load("waiting")
    (waiting, numbers, refusals) = (kept?.waiting ?? [], kept?.numbers ?? [:], kept?.refusals ?? [])
    downloads = load("downloads") ?? DownloadState()
    unsent = waiting.count
  }

  // MARK: storage

  private struct Kept: Codable { var waiting: [Waiting]; var numbers: [String: String]; var refusals: [Refusal] }

  private func file(_ name: String) -> URL { home.appendingPathComponent("\(name).json") }
  private func load<T: Decodable>(_ name: String) -> T? { (try? Data(contentsOf: file(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
  /// Protected like other documents, but readable after the first unlock so work can finish in the background.
  @discardableResult private func save<T: Encodable>(_ v: T, _ name: String) -> Bool {
    do {
      let d = try JSONEncoder().encode(v)
      #if os(iOS)
        try d.write(to: file(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      #else
        try d.write(to: file(name), options: .atomic)
      #endif
      return true
    } catch { return false }
  }
  private func keep() { storageFailed = !save(Kept(waiting: waiting, numbers: numbers, refusals: refusals), "waiting") }
  /// Tries the last failed write again.
  public func saveAgain() -> Bool { keep(); return !storageFailed }

  // MARK: which Mac

  /// Checks that a Reddle answers there, and makes it the one this phone uses.
  public func connect(to origin: URL) async throws {
    let h = try await Link(origin).hello(), l = Link(origin, library: h.id)
    let moved = mac != nil && mac?.id != h.id
    if let old = mac, moved {
      stop()
      files.stopAllDownloads()
      onLeave()
      // Work for the other Mac stays in a folder of its own until that Mac is back.
      let away = home.appendingPathComponent("other-\(old.id)"), here = home.appendingPathComponent("other-\(h.id)")
      try? FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
      let own = ["mac.json", "library.json", "waiting.json", "review.json", "downloads.json", "versions"]
      for f in own { try? FileManager.default.removeItem(at: away.appendingPathComponent(f)); try? FileManager.default.moveItem(at: home.appendingPathComponent(f), to: away.appendingPathComponent(f)) }
      for f in own { try? FileManager.default.moveItem(at: here.appendingPathComponent(f), to: home.appendingPathComponent(f)) }
      try? FileManager.default.createDirectory(at: home.appendingPathComponent("versions"), withIntermediateDirectories: true)
      let kept: Kept? = load("waiting")
      (waiting, numbers, refusals) = (kept?.waiting ?? [], kept?.numbers ?? [:], kept?.refusals ?? [])
      downloads = load("downloads") ?? DownloadState()
      downloadRevision += 1
      (library, base, workspace, shownId, tags, lastSync) = (load("library"), nil, nil, nil, [:], nil)
      unsent = waiting.count
    }
    let m = Mac(id: h.id, name: h.name, origin: origin)
    mac = m
    save(m, "mac")
    (link, files.link) = (l, l)
    working?.cancel()
    if moved { onArrive() }
    restart()
  }

  /// Fetches the list once, so there is something to show right after connecting.
  public func firstLook() async throws {
    guard let link else { return }
    do { try await readLibrary(link) } catch { throw Away.from(error) }
  }

  // MARK: showing a version

  /// Shows what is stored at once, and gets the latest from the Mac.
  public func show(version id: String) {
    guard shownId != id else { return }
    (shownId, versionGone) = (id, false)
    base = load("versions/\(id)")
    if base == nil { tags[id] = nil }
    rebuild()
    stale = true
    work()
  }
  var isShowing: Bool { shownId != nil }
  public func isStored(version id: String) -> Bool { FileManager.default.fileExists(atPath: file("versions/\(id)").path) }

  /// The number the Mac gave a note made here, or the id as it is.
  public func real(_ id: String) -> String { numbers[id] ?? id }

  private func renamed(_ c: Change) -> Change {
    var c = c
    func r(_ n: String) -> String { numbers[n] ?? n }
    switch c.act {
    case .add, .verdict: break
    case .text(let n, let b, let w): c.act = .text(note: r(n), body: b, was: w)
    case .marks(let n, let m, let t): c.act = .marks(note: r(n), marks: m, markedAt: t)
    case .span(let n, let a, let b): c.act = .span(note: r(n), from: a, to: b)
    case .reply(let n, let b): c.act = .reply(note: r(n), body: b)
    case .accept(let n, let f, let t): c.act = .accept(note: r(n), fix: f, reply: t)
    case .reopen(let n, let t): c.act = .reopen(note: r(n), reply: t)
    case .status(let n, let s, let a): c.act = .status(note: r(n), status: s, assignee: a)
    case .remove(let n, let v): c.act = .remove(note: r(n), verdict: v)
    case .restore(let n, let v): c.act = .restore(note: r(n), verdict: v)
    case .sent(let h, let ns, let t): c.act = .sent(handoff: h, notes: ns.map(r), at: t)
    }
    return c
  }

  private func show(_ w: Waiting, in ws: inout Workspace) {
    let c = renamed(w.change)
    if case .restore(let id, let v) = c.act, var n = w.note, !ws.notes.contains(where: { $0.id == id }) {
      n.id = id
      ws.notes.append(n)
      if let v, let i = ws.screens.firstIndex(where: { $0.id == n.screenId }) { ws.screens[i].verdict = v }
    }
    ws.apply(c)
  }
  private func rebuild() {
    guard var ws = base else { workspace = nil; return }
    for w in waiting where w.versionId == ws.version.id { show(w, in: &ws) }
    if ws != workspace { workspace = ws; onChange() }
  }

  // MARK: doing things

  /// Shows a change, keeps it on this phone, and sends it when it can. Returns the id a new note goes by.
  /// `note` is the note as it was, for bringing back one that was deleted.
  @discardableResult public func perform(_ act: Change.Act, id: String = Change.newId(), note: Note? = nil) -> String {
    guard let v = workspace?.version.id else { return id }
    let c = Change(id: id, act)
    // Typing goes into the change that still waits.
    var list = waiting.map(\.change)
    list.queue(c, sent: waiting.prefix(while: \.tried).count)
    if list.count == waiting.count, let i = list.indices.first(where: { list[$0] != waiting[$0].change }) { waiting[i].change = list[i] } else if list.count > waiting.count {
      waiting.append(Waiting(change: c, versionId: v, note: note))
    }
    keep()
    unsent = waiting.count
    if var ws = workspace { show(Waiting(change: c, versionId: v, note: note), in: &ws); workspace = ws; onChange() }
    if case .text = act { workSoon() } else { work() }
    return id
  }

  public func forget(refusal id: String) {
    refusals.removeAll { $0.id == id }
    keep()
  }

  /// The words an agent needs, written on the Mac. Perform `.sent` once they went somewhere.
  public func handOff(_ noteIds: [String], scope: String) async throws -> Remote.Prompt {
    guard let link, let v = workspace?.version.id else { throw Away(.unreachable, "Connect to your Mac to hand off notes") }
    let ids = noteIds.map(real)
    do { return try await link.post("/api/handoff", Remote.HandOff(versionId: v, noteIds: ids, scope: scope), as: Remote.Prompt.self).value! } catch let e as Link.Failed { throw e } catch { throw Away.from(error) }
  }

  // MARK: keeping up with the Mac

  /// Call when the app comes to the front.
  public func start() {
    guard link != nil, hearing == nil else { return }
    tries = 0
    hear()
  }
  /// Call when the app leaves. What was changed stays, and goes out next time if there is no time now.
  public func stop() {
    hearing?.cancel()
    hearing = nil
    if case .live = reach { reach = .connecting }
  }
  /// Tries at once, for "Try again" and when the network came back.
  public func restart() {
    stop()
    if link != nil { start() }
  }
  /// The phone has another network now.
  public func reachable() { if case .away(let a) = reach, a.retries { restart() } }
  /// Waits until everything is sent, or gives up. For the last seconds in the background.
  public func finish() async {
    soon?.cancel()
    work()
    await working?.value
  }

  private func hear() {
    guard let link else { return }
    if case .away = reach {} else { reach = .connecting }
    hearing = Task { [weak self] in
      while !Task.isCancelled {
        do {
          // Another data folder can turn up at the same address, and its notes have the same numbers.
          let h = try await link.hello()
          guard let self, !Task.isCancelled else { return }
          guard h.id == self.mac?.id else { throw Away(.wrong, "Another Reddle answers at this address. Scan the code on your Mac again.") }
          if h.name != self.mac?.name { self.mac?.name = h.name; if let m = self.mac { self.save(m, "mac") } }
          try await link.listen { [weak self] stamp in await self?.heard(stamp) }
        } catch {
          guard let self, !Task.isCancelled else { return }
          let a = Away.from(error)
          self.reach = .away(a)
          guard a.retries else { self.hearing = nil; return }
          let wait = self.pauses[min(self.tries, self.pauses.count - 1)]
          self.tries += 1
          try? await Task.sleep(for: .seconds(wait))
        }
      }
    }
  }

  private func heard(_ stamp: String) {
    tries = 0
    if reach != .live { reach = .live }
    if let p = files.progress, p.paused, p.problem != nil {
      let ws: Workspace? = base?.version.id == p.versionId ? base : load("versions/\(p.versionId)")
      if let ws { files.download(ws) }
    }
    stale = true
    work()
  }

  private func workSoon() {
    soon?.cancel()
    soon = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      if !Task.isCancelled { self?.work() }
    }
  }

  /// One conversation at a time: first say what was done here, then ask what is new. In that order nothing ever shows twice.
  private func work() {
    guard working == nil, let link else { return }
    working = Task { [weak self] in
      while let self, self.link === link {
        do {
          if !self.waiting.isEmpty { try await self.send(link) } else if self.stale {
            self.stale = false
            do { try await self.read(link) } catch { self.stale = true; throw error }
          } else { break }
          // The Mac answered, so there is no reason to wait for the next try.
          if case .away(let a) = self.reach, a.retries, self.hearing != nil, self.link === link { self.stop(); self.tries = 0; self.hear() }
        } catch {
          // The line that stays open finds out when the Mac is back, and starts this again. What went wrong with another Mac says nothing about this one.
          if self.link === link { self.lost(error) }
          break
        }
      }
      guard let self else { return }
      self.working = nil
      if self.link !== link { self.work() }  // another Mac since
    }
  }

  /// A question to the Mac has no answer yet.
  var isTalking: Bool { working != nil }

  private func lost(_ error: Error) {
    guard !(error is CancellationError), (error as? URLError)?.code != .cancelled, !(error is Link.Failed) else { return }
    let a = Away.from(error), listening = hearing != nil
    stop()
    reach = .away(a)
    if listening, a.retries { hear() }
  }

  private func send(_ link: Link) async throws {
    var size = 0
    // Drawings can be large, and one request must stay small enough for a slow line.
    let count = waiting.prefix(40).prefix { w in
      size += (try? JSONEncoder().encode(w.change).count) ?? 0
      return size < 2 << 20
    }.count
    for i in 0..<min(max(1, count), waiting.count) { waiting[i].tried = true }
    keep()
    let batch = Array(waiting.prefix(max(1, count)))
    let a = try await link.post("/api/changes", Remote.Changes(batch.map(\.change), showing: shownId), as: Remote.Changed.self)
    guard self.link === link, let done = a.value else { return }
    for o in done.outcomes {
      guard let w = batch.first(where: { $0.change.id == o.id }) else { continue }
      if let n = o.note { numbers[o.id] = n }
      if let p = o.problem { refusals.append(Refusal(id: o.id, problem: p, text: Desk.words(w.change))) }
    }
    waiting.removeFirst(batch.count)
    // The numbers are needed as long as something refers to a note by its first id. The last few hundred are plenty.
    if numbers.count > 600 { let used = Set(waiting.compactMap(\.change.note)); numbers = numbers.filter { used.contains($0.key) || base?.notes.contains { [v = $0.value] n in n.id == v } == true } }
    keep()
    unsent = waiting.count
    for o in done.outcomes { if let n = o.note, Change.isNew(o.id), n != o.id { onRenamed(o.id, n) } }
    if let ws = done.workspace, ws.version.id == shownId { store(ws); tags[ws.version.id] = nil }
    absorb(batch.filter { w in w.versionId != done.workspace?.version.id && !done.outcomes.contains { $0.id == w.change.id && $0.problem != nil } })
    rebuild()
    stale = true  // the counts in the list changed too
  }

  /// Puts what the Mac took into the stored copy of a version that is not on show, so it is still there without the Mac.
  private func absorb(_ done: [Waiting]) {
    for v in Set(done.map(\.versionId)) {
      guard var ws: Workspace = base?.version.id == v ? base : load("versions/\(v)") else { continue }
      for w in done where w.versionId == v { show(w, in: &ws) }
      for i in ws.notes.indices { ws.notes[i].id = real(ws.notes[i].id) }
      if base?.version.id == v { store(ws) } else { save(ws, "versions/\(v)") }
      tags[v] = nil
    }
  }

  static func words(_ c: Change) -> String? {
    let t: String
    switch c.act {
    case .add(let d): t = d.body
    case .text(_, let b, _): t = b
    case .reply(_, let b), .accept(_, _, let b), .reopen(_, let b): t = b
    default: return nil
    }
    return t.isEmpty ? nil : t
  }

  private func store(_ ws: Workspace) {
    base = ws
    save(ws, "versions/\(ws.version.id)")
  }

  private func readLibrary(_ link: Link) async throws {
    let a = try await link.get("/api/library", tag: library == nil ? nil : tags["library"], as: [ProjectSummary].self)
    guard self.link === link else { return }
    tags["library"] = a.tag
    lastSync = Date()
    guard let v = a.value else { return }
    guard v.flatMap(\.versions).allSatisfy({ Remote.plain($0.id) }) else { throw Away(.wrong, "That isn\u{2019}t a Reddle address.") }
    library = v
    save(v, "library")
    onChange()
    // Versions that are gone from the Mac go here too, with their pictures.
    let live = Set(v.flatMap(\.versions).map(\.id)), dir = home.appendingPathComponent("versions")
    var dropped = false
    for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
      let id = f.deletingPathExtension().lastPathComponent
      if !live.contains(id), !waiting.contains(where: { $0.versionId == id }) {
        try? FileManager.default.removeItem(at: f)
        downloads.completed.removeValue(forKey: id)
        downloads.released.remove(id)
        dropped = true
      }
    }
    if dropped {
      saveDownloads()
      prune()
    }
  }

  private func read(_ link: Link) async throws {
    try await readLibrary(link)
    guard let id = shownId else { return }
    do {
      let a = try await link.get("/api/versions/\(id)", tag: base == nil ? nil : tags[id], as: Workspace.self)
      guard self.link === link, shownId == id else { stale = true; return }
      if let ws = a.value {
        guard ws.version.id == id else { throw Away(.wrong, "That isn\u{2019}t a Reddle address.") }
        let before = Set(base?.screens.flatMap(\.captures).map(\.media) ?? [])
        store(ws)
        if !before.subtracting(ws.screens.flatMap(\.captures).map(\.media)).isEmpty { prune() }
      }
      tags[id] = a.tag
      versionGone = false
      rebuild()
    } catch let e as Link.Failed where e.status == 404 { if shownId == id { versionGone = true } }
  }

  private func prune() {
    let scopes = Desk.readScopes(home: home, currentMac: mac, currentLibrary: library ?? [], currentWaiting: waiting, currentDownloads: downloads, currentBase: base)
    var used: Set<String> = []
    for scope in scopes {
      for (id, ws) in scope.workspaces where !scope.downloads.released.contains(id) {
        used.formUnion(ws.screens.flatMap(\.captures).map(\.media))
      }
    }
    files.prune(keeping: used)
  }

  // MARK: offline downloads and storage

  private func saveDownloads() {
    save(downloads, "downloads")
    downloadRevision += 1
  }

  private func downloadStarted(_ ws: Workspace) {
    if !isStored(version: ws.version.id) { save(ws, "versions/\(ws.version.id)") }
    if downloads.released.remove(ws.version.id) != nil { saveDownloads() } else { downloadRevision += 1 }
  }

  private func downloadFinished(_ ws: Workspace) {
    downloads.released.remove(ws.version.id)
    downloads.completed[ws.version.id] = Set(ws.screens.flatMap(\.captures).map(\.media))
    saveDownloads()
  }

  /// If a capture is fetched while the open version was previously released, restore ownership so files aren't orphaned.
  private func fileArrived(_ key: String) {
    guard let id = shownId, downloads.released.contains(id), let ws = base, ws.version.id == id else { return }
    if Files.mediaKeys(for: ws).contains(key) {
      downloads.released.remove(id)
      saveDownloads()
    }
  }

  /// Marks a version as actively caching captures again after its offline copy was removed.
  public func markTouched(versionId: String) {
    guard downloads.released.remove(versionId) != nil else { return }
    saveDownloads()
  }

  public func isReleased(version id: String) -> Bool { downloads.released.contains(id) }

  /// Missing media keys of a released version, so relaunching does not silently re-fetch removed captures.
  public func releasedMissingKeys(for ws: Workspace) -> Set<String> {
    guard downloads.released.contains(ws.version.id) else { return [] }
    var out: Set<String> = []
    for c in ws.screens.flatMap(\.captures) where Remote.isMedia(c.media) {
      if files.local(c) == nil { out.insert(Files.key(c.media, nil)) }
      if files.local(c, width: Files.small) == nil { out.insert(Files.key(c.media, Files.small)) }
    }
    return out
  }

  public func unsentCount(for versionId: String) -> Int { waiting.count { $0.versionId == versionId } }

  /// Current download state of a workspace, for menus and buttons.
  public func downloadState(for ws: Workspace) -> VersionDownloadState {
    _ = files.arrivals
    _ = downloadRevision
    let captures = ws.screens.flatMap(\.captures)
    guard !captures.isEmpty else { return .none }
    if let p = files.transfer(for: ws.version.id), !p.finished {
      return p.paused ? .paused(done: p.done, total: p.total, problem: p.problem) : .downloading(done: p.done, total: p.total)
    }
    if downloads.released.contains(ws.version.id) { return .notDownloaded(hasLocalMedia: false) }
    let missing = files.missing(ws)
    let explicit = downloads.completed[ws.version.id] != nil
    if missing.isEmpty { return .downloaded(captures: captures.count, isExplicit: explicit) }
    if explicit { return .updateAvailable(newCaptures: missing.count, total: captures.count) }
    let anyLocal = captures.contains(where: files.hasAnyLocal)
    return .notDownloaded(hasLocalMedia: anyLocal)
  }

  /// Reads a stored version's workspace without switching the open one, optionally refreshing it from the Mac.
  public func workspace(for versionId: String, refresh: Bool = true) async -> Workspace? {
    if versionId == shownId, let ws = workspace { return ws }
    var stored: Workspace? = base?.version.id == versionId ? base : load("versions/\(versionId)")
    if refresh, let link, Remote.plain(versionId) {
      if let a = try? await link.get("/api/versions/\(versionId)", tag: stored == nil ? nil : tags[versionId], as: Workspace.self), self.link === link {
        if let ws = a.value, ws.version.id == versionId {
          stored = ws
          if !downloads.released.contains(versionId) || downloads.completed[versionId] != nil || isStored(version: versionId) {
            save(ws, "versions/\(versionId)")
          }
        }
        tags[versionId] = a.tag
      }
    }
    guard var ws = stored else { return nil }
    for w in waiting where w.versionId == versionId { show(w, in: &ws) }
    return ws
  }

  /// Lightly checks non-current downloaded versions against the Mac using ETags so updates show up accurately.
  public func refreshStoredVersions() async {
    guard let link, reach == .live else { return }
    let ids = Set(downloads.completed.keys).subtracting(shownId.map { [$0] } ?? [])
    for id in ids where Remote.plain(id) {
      guard !Task.isCancelled, self.link === link else { return }
      guard downloads.completed[id] != nil, !downloads.released.contains(id) else { continue }
      let hasLocal = isStored(version: id)
      guard let a = try? await link.get("/api/versions/\(id)", tag: hasLocal ? tags[id] : nil, as: Workspace.self), self.link === link else { continue }
      // Recheck ownership after awaiting network so a concurrent removal isn't undone.
      guard downloads.completed[id] != nil, !downloads.released.contains(id) else { continue }
      if let ws = a.value, ws.version.id == id { save(ws, "versions/\(id)") }
      tags[id] = a.tag
    }
    downloadRevision += 1
  }

  private struct ScopeData: Sendable {
    var macId: String
    var macName: String
    var isCurrent: Bool
    var folder: URL
    var library: [ProjectSummary]
    var waiting: [Waiting]
    var downloads: DownloadState
    var workspaces: [String: Workspace]
    var replyDraftNotes: Set<String>
  }

  private struct ReviewReplies: Decodable { var replies: [String: String]? }

  private nonisolated static func loadFrom<T: Decodable>(_ dir: URL, _ name: String) -> T? {
    (try? Data(contentsOf: dir.appendingPathComponent("\(name).json"))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
  }

  private func saveTo<T: Encodable>(_ v: T, in dir: URL, _ name: String) {
    guard let d = try? JSONEncoder().encode(v) else { return }
    let u = dir.appendingPathComponent("\(name).json")
    #if os(iOS)
      try? d.write(to: u, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    #else
      try? d.write(to: u, options: .atomic)
    #endif
  }

  private nonisolated static func loadWorkspaces(in dir: URL, currentBase: Workspace?) -> [String: Workspace] {
    var out: [String: Workspace] = [:]
    let vdir = dir.appendingPathComponent("versions")
    for f in (try? FileManager.default.contentsOfDirectory(at: vdir, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
      let id = f.deletingPathExtension().lastPathComponent
      if let ws: Workspace = loadFrom(vdir, id) { out[id] = ws }
    }
    if let b = currentBase { out[b.version.id] = b }
    return out
  }

  private nonisolated static func draftNotes(in dir: URL) -> Set<String> {
    guard let r: ReviewReplies = loadFrom(dir, "review"), let map = r.replies else { return [] }
    return Set(map.compactMap { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.key })
  }

  private nonisolated static func readScopes(
    home: URL,
    currentMac: Mac?,
    currentLibrary: [ProjectSummary],
    currentWaiting: [Waiting],
    currentDownloads: DownloadState,
    currentBase: Workspace?,
    liveDraftNotes: Set<String> = []
  ) -> [ScopeData] {
    var out: [ScopeData] = []
    if let m = currentMac {
      out.append(ScopeData(
        macId: m.id, macName: m.name, isCurrent: true, folder: home,
        library: currentLibrary, waiting: currentWaiting, downloads: currentDownloads,
        workspaces: loadWorkspaces(in: home, currentBase: currentBase),
        replyDraftNotes: liveDraftNotes.union(draftNotes(in: home))))
    }
    let entries = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
    for u in entries where u.lastPathComponent.hasPrefix("other-") {
      guard (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
      let otherId = String(u.lastPathComponent.dropFirst(6))
      if otherId == currentMac?.id { continue }
      let otherMac: Mac? = loadFrom(u, "mac")
      let kept: Kept? = loadFrom(u, "waiting")
      let dl: DownloadState = loadFrom(u, "downloads") ?? DownloadState()
      let lib: [ProjectSummary] = loadFrom(u, "library") ?? []
      let wss = loadWorkspaces(in: u, currentBase: nil)
      guard !wss.isEmpty else { continue }
      out.append(ScopeData(
        macId: otherMac?.id ?? otherId, macName: otherMac?.name ?? "Another Mac", isCurrent: false, folder: u,
        library: lib, waiting: kept?.waiting ?? [], downloads: dl, workspaces: wss,
        replyDraftNotes: draftNotes(in: u)))
    }
    return out
  }

  private nonisolated static func hasReplyDraft(in ws: Workspace, draftNotes: Set<String>) -> Bool {
    guard !draftNotes.isEmpty else { return false }
    return ws.notes.contains { draftNotes.contains($0.id) }
  }

  /// Measures local offline media across all projects, versions, and paired Macs off the main actor.
  public func storage(draftVersionIds: Set<String> = [], draftNoteIds: Set<String> = []) async -> Storage {
    let mediaFolder = files.folder
    let availableBytes = files.availableSpace()
    let homeDir = home
    let currentMac = mac
    let currentLib = library ?? []
    let currentWait = waiting
    let currentDL = downloads
    let currentBase = base
    let currentShown = shownId
    let transfers = Dictionary(uniqueKeysWithValues: files.activeTransfers.map { ($0.versionId, $0) })

    return await Task.detached(priority: .userInitiated) {
      let sizes = Files.fileSizes(in: mediaFolder)
      let totalBytes = sizes.values.reduce(0, +)
      let scopes = Desk.readScopes(
        home: homeDir, currentMac: currentMac, currentLibrary: currentLib,
        currentWaiting: currentWait, currentDownloads: currentDL,
        currentBase: currentBase, liveDraftNotes: draftNoteIds)

      struct RawVersion {
        var scope: ScopeData
        var ws: Workspace
        var summary: VersionSummary?
        var projectSummary: ProjectSummary?
        var keys: Set<String>
        var status: Storage.Status
        var isExplicit: Bool
        var captureCount: Int
      }

      var raw: [RawVersion] = []
      var refCounts: [String: Int] = [:]

      for scope in scopes {
        var versionSummaries: [String: (ProjectSummary, VersionSummary)] = [:]
        for p in scope.library { for v in p.versions { versionSummaries[v.id] = (p, v) } }

        for (vid, ws) in scope.workspaces {
          let transfer = scope.isCurrent ? transfers[vid] : nil
          let transferring = transfer != nil
          if scope.downloads.released.contains(vid), !transferring { continue }
          let captures = ws.screens.flatMap(\.captures)
          let keys = Files.mediaKeys(for: ws).filter { sizes[$0] != nil }
          if keys.isEmpty, !transferring { continue }

          let saved = captures.filter {
            Remote.isMedia($0.media) && sizes[Files.key($0.media, nil)] != nil && sizes[Files.key($0.media, Files.small)] != nil
          }.count
          let anyFull = captures.contains { Remote.isMedia($0.media) && sizes[Files.key($0.media, nil)] != nil }
          let explicit = scope.downloads.completed[vid] != nil || transferring

          let status: Storage.Status
          if let p = transfer {
            status = p.paused ? .paused(done: p.done, total: p.total, problem: p.problem) : .downloading(done: p.done, total: p.total)
          } else if captures.count > 0, saved == captures.count {
            status = .downloaded(captures: captures.count)
          } else if scope.downloads.completed[vid] != nil {
            status = .updateAvailable(newCaptures: max(1, captures.count - saved), saved: saved, total: captures.count)
          } else if !anyFull {
            status = .previewsOnly(total: captures.count)
          } else {
            status = .partial(saved: saved, total: captures.count)
          }

          for k in keys { refCounts[k, default: 0] += 1 }
          let pair = versionSummaries[vid]
          raw.append(RawVersion(
            scope: scope, ws: ws, summary: pair?.1, projectSummary: pair?.0,
            keys: keys, status: status, isExplicit: explicit, captureCount: captures.count))
        }
      }

      var byProject: [String: [Storage.VersionItem]] = [:]
      var projectMeta: [String: (macId: String, macName: String, isCurrent: Bool, projectId: String, projectName: String, lastActivity: Int64)] = [:]
      var hasBrowsed = false

      for r in raw {
        if !r.isExplicit { hasBrowsed = true }
        let bytes = r.keys.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
        let freed = r.keys.reduce(Int64(0)) { $0 + (refCounts[$1] == 1 ? (sizes[$1] ?? 0) : 0) }
        let shared = r.keys.contains { refCounts[$0, default: 0] > 1 }
        let siblings = r.projectSummary?.versions.map(\.version) ?? [r.ws.version]
        let place = r.ws.version.placeLabel(among: siblings, full: true)
        let lastActivity = r.summary?.lastActivity ?? r.ws.version.updatedAt
        let unsent = r.scope.waiting.count { $0.versionId == r.ws.version.id }
        let hasDrafts = (r.scope.isCurrent && draftVersionIds.contains(r.ws.version.id))
          || Desk.hasReplyDraft(in: r.ws, draftNotes: r.scope.replyDraftNotes)

        let item = Storage.VersionItem(
          macId: r.scope.macId, macName: r.scope.macName, isCurrentMac: r.scope.isCurrent,
          projectId: r.ws.project.id, projectName: r.ws.project.name,
          versionId: r.ws.version.id, versionName: r.ws.version.name,
          place: place, lastActivity: lastActivity, status: r.status,
          bytes: bytes, freedBytes: freed, hasSharedFiles: shared,
          isExplicit: r.isExplicit, isCurrent: r.scope.isCurrent && r.ws.version.id == currentShown,
          unsentCount: unsent, hasDrafts: hasDrafts, captureCount: r.captureCount, mediaKeys: r.keys)

        let groupKey = "\(r.scope.macId):\(r.ws.project.id)"
        byProject[groupKey, default: []].append(item)
        let projActivity = max(projectMeta[groupKey]?.lastActivity ?? 0, r.projectSummary?.lastActivity ?? lastActivity)
        projectMeta[groupKey] = (r.scope.macId, r.scope.macName, r.scope.isCurrent, r.ws.project.id, r.ws.project.name, projActivity)
      }

      func buildGroups(current: Bool) -> [Storage.ProjectGroup] {
        projectMeta.compactMap { key, meta -> Storage.ProjectGroup? in
          guard meta.isCurrent == current, let items = byProject[key], !items.isEmpty else { return nil }
          let sortedItems = items.sorted { a, b in a.lastActivity != b.lastActivity ? a.lastActivity > b.lastActivity : a.versionName < b.versionName }
          let unionKeys = sortedItems.reduce(into: Set<String>()) { $0.formUnion($1.mediaKeys) }
          var inProjectCounts: [String: Int] = [:]
          for it in sortedItems { for k in it.mediaKeys { inProjectCounts[k, default: 0] += 1 } }
          let bytes = unionKeys.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
          let freed = unionKeys.reduce(Int64(0)) { sum, k in
            let outside = refCounts[k, default: 0] - inProjectCounts[k, default: 0]
            return sum + (outside == 0 ? (sizes[k] ?? 0) : 0)
          }
          let sharedOutside = unionKeys.contains { (refCounts[$0, default: 0] - inProjectCounts[$0, default: 0]) > 0 }
          return Storage.ProjectGroup(
            macId: meta.macId, macName: meta.macName, isCurrentMac: meta.isCurrent,
            projectId: meta.projectId, projectName: meta.projectName, lastActivity: meta.lastActivity,
            bytes: bytes, freedBytes: freed, hasSharedFiles: sharedOutside, versions: sortedItems)
        }.sorted { a, b in a.bytes != b.bytes ? a.bytes > b.bytes : a.lastActivity > b.lastActivity }
      }

      let currentGroups = buildGroups(current: true)
      let otherGroups = buildGroups(current: false)
      let accountedKeys = Set(refCounts.keys)
      let orphanBytes = sizes.reduce(Int64(0)) { $0 + (accountedKeys.contains($1.key) ? 0 : $1.value) }
      let hasShared = refCounts.values.contains { $0 > 1 }
      let currentCount = currentGroups.reduce(0) { $0 + $1.versions.count }
      let otherCount = otherGroups.reduce(0) { $0 + $1.versions.count }

      return Storage(
        totalBytes: totalBytes,
        availableBytes: availableBytes,
        currentMacName: currentMac?.name,
        projects: currentGroups,
        otherMacProjects: otherGroups,
        otherBytes: orphanBytes,
        hasSharedCaptures: hasShared,
        hasBrowsedCaptures: hasBrowsed,
        allFreedBytes: totalBytes,
        totalVersionCount: currentCount + otherCount,
        currentMacVersionCount: currentCount)
    }.value
  }

  /// Removes the local offline copy of one version, preserving shared captures used by other versions and all unsent work.
  public func removeDownload(macId: String, versionId: String, keepWorkspace: Bool = false, draftNoteIds: Set<String> = []) async -> RemovalResult {
    await removeVersions(macId: macId, versionIds: [versionId], keepWorkspaces: keepWorkspace ? [versionId] : [], draftNoteIds: draftNoteIds)
  }

  /// Removes local offline copies for all listed versions of a project in one pass.
  public func removeProjectDownloads(macId: String, versionIds: [String], keepWorkspaces: Set<String> = [], draftNoteIds: Set<String> = []) async -> RemovalResult {
    await removeVersions(macId: macId, versionIds: versionIds, keepWorkspaces: keepWorkspaces, draftNoteIds: draftNoteIds)
  }

  private func removeVersions(macId: String, versionIds: [String], keepWorkspaces: Set<String>, draftNoteIds: Set<String>) async -> RemovalResult {
    let targetIds = Set(versionIds)
    guard !targetIds.isEmpty else { return RemovalResult(freedBytes: 0, removedKeys: [], removedMedia: [], failedFiles: 0) }
    let scopes = Desk.readScopes(
      home: home, currentMac: mac, currentLibrary: library ?? [],
      currentWaiting: waiting, currentDownloads: downloads,
      currentBase: base, liveDraftNotes: draftNoteIds)
    guard let targetScope = scopes.first(where: { $0.macId == macId }) else {
      return RemovalResult(freedBytes: 0, removedKeys: [], removedMedia: [], failedFiles: 0)
    }

    if targetScope.isCurrent {
      for vid in targetIds { files.cancelDownload(versionId: vid) }
    }

    // Collect candidate media keys per version and across targets before mutating metadata.
    var keysByVersion: [String: Set<String>] = [:]
    var candidateKeys: Set<String> = []
    var keyToMedia: [String: String] = [:]
    for vid in targetIds {
      guard let ws = targetScope.workspaces[vid] else { continue }
      var vKeys: Set<String> = []
      for c in ws.screens.flatMap(\.captures) where Remote.isMedia(c.media) {
        let fk = Files.key(c.media, nil), sk = Files.key(c.media, Files.small)
        vKeys.insert(fk); vKeys.insert(sk)
        candidateKeys.insert(fk); candidateKeys.insert(sk)
        keyToMedia[fk] = c.media; keyToMedia[sk] = c.media
      }
      keysByVersion[vid] = vKeys
    }

    // Compute retained keys excluding the targeted versions (without mutating disk metadata yet).
    var retained: Set<String> = []
    for scope in scopes {
      for (vid, ws) in scope.workspaces where !scope.downloads.released.contains(vid) {
        if scope.macId == macId, targetIds.contains(vid) { continue }
        retained.formUnion(Files.mediaKeys(for: ws))
      }
    }
    let toDelete = candidateKeys.subtracting(retained)

    // Delete files FIRST so any failed deletion leaves metadata intact for a truthful retry.
    let (freed, failedKeys, deletedKeys) = await files.remove(keys: toDelete)

    var dl = targetScope.downloads
    for vid in targetIds {
      let vFailed = !(keysByVersion[vid]?.isDisjoint(with: failedKeys) ?? true)
      guard !vFailed else { continue }
      dl.completed.removeValue(forKey: vid)
      let hasUnsent = targetScope.waiting.contains { $0.versionId == vid }
      let hasDraft = targetScope.workspaces[vid].map { Desk.hasReplyDraft(in: $0, draftNotes: targetScope.replyDraftNotes) } ?? false
      let mustKeep = keepWorkspaces.contains(vid) || hasUnsent || hasDraft || (targetScope.isCurrent && vid == shownId)
      if mustKeep {
        dl.released.insert(vid)
      } else {
        dl.released.remove(vid)
        try? FileManager.default.removeItem(at: targetScope.folder.appendingPathComponent("versions/\(vid).json"))
        if targetScope.isCurrent { tags[vid] = nil }
      }
    }
    if targetScope.isCurrent {
      downloads = dl
      saveDownloads()
    } else {
      saveTo(dl, in: targetScope.folder, "downloads")
      downloadRevision += 1
    }

    let removedMedia = Set(deletedKeys.compactMap { keyToMedia[$0] })
    return RemovalResult(freedBytes: freed, removedKeys: deletedKeys, removedMedia: removedMedia, failedFiles: failedKeys.count)
  }

  /// Removes all offline downloads and cached captures on this iPhone, preserving all unsent changes and drafts.
  public func removeAllDownloads(keepWorkspaces: Set<String> = [], draftNoteIds: Set<String> = []) async -> RemovalResult {
    let scopes = Desk.readScopes(
      home: home, currentMac: mac, currentLibrary: library ?? [],
      currentWaiting: waiting, currentDownloads: downloads,
      currentBase: base, liveDraftNotes: draftNoteIds)
    var keyToMedia: [String: String] = [:]
    for scope in scopes {
      for ws in scope.workspaces.values {
        for c in ws.screens.flatMap(\.captures) where Remote.isMedia(c.media) {
          keyToMedia[Files.key(c.media, nil)] = c.media
          keyToMedia[Files.key(c.media, Files.small)] = c.media
        }
      }
    }

    // Delete files FIRST so any failure leaves affected workspaces retryable.
    let (freed, failedKeys, deletedKeys) = await files.removeAllVerified()

    for scope in scopes {
      var dl = scope.downloads
      for (vid, ws) in scope.workspaces {
        let vKeys = Files.mediaKeys(for: ws)
        guard vKeys.isDisjoint(with: failedKeys) else { continue }
        dl.completed.removeValue(forKey: vid)
        let hasUnsent = scope.waiting.contains { $0.versionId == vid }
        let hasDraft = Desk.hasReplyDraft(in: ws, draftNotes: scope.replyDraftNotes)
        let mustKeep = (scope.isCurrent && (vid == shownId || keepWorkspaces.contains(vid))) || hasUnsent || hasDraft
        if mustKeep {
          dl.released.insert(vid)
        } else {
          dl.released.remove(vid)
          try? FileManager.default.removeItem(at: scope.folder.appendingPathComponent("versions/\(vid).json"))
          if scope.isCurrent { tags[vid] = nil }
        }
      }
      if scope.isCurrent {
        downloads = dl
        saveDownloads()
      } else {
        saveTo(dl, in: scope.folder, "downloads")
      }
    }
    downloadRevision += 1
    let removedMedia = Set(deletedKeys.compactMap { keyToMedia[$0] })
    return RemovalResult(freedBytes: freed, removedKeys: deletedKeys, removedMedia: removedMedia, failedFiles: failedKeys.count)
  }
}
