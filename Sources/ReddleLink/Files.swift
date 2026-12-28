import CryptoKit
import Foundation
import Observation
import ReddleCore

/// The captures on this phone. Fetches what is missing and keeps it, so it is there without the Mac.
@MainActor @Observable public final class Files {
  /// How far a download of a whole version is, counted in logical captures.
  public struct Progress: Codable, Equatable, Sendable {
    public var versionId: String
    public var done = 0, total = 0
    public var paused = false
    public var problem: String?
    public var finished: Bool { total > 0 && done >= total }
  }

  /// What downloading the rest of a version will need.
  public struct Estimate: Equatable, Sendable {
    /// Bytes still needed for missing originals and previews, or nil if size could not be checked.
    public var bytes: Int64?
    /// True when any preview size had to be estimated instead of measured.
    public var estimated = false
    public var missingCaptures: Int
    public var missingVideos: Int
    public var totalCaptures: Int
    public var completeCaptures: Int
    public var hasLocalPreviews: Bool
    public var availableBytes: Int64?
    public var shortfall: Int64? {
      guard let bytes, let availableBytes, bytes > availableBytes else { return nil }
      return bytes - availableBytes
    }
  }

  public private(set) var progress: Progress?
  /// Paused transfers preserved when another version starts downloading.
  public private(set) var paused: [String: Progress] = [:]
  /// Goes up when a file arrives or goes, so views look again.
  public private(set) var arrivals = 0

  @ObservationIgnored let folder: URL
  @ObservationIgnored var link: Link?
  @ObservationIgnored var onDownloadStart: ((Workspace) -> Void)?
  @ObservationIgnored var onDownloadFinished: ((Workspace) -> Void)?
  @ObservationIgnored var onFileSaved: ((String) -> Void)?
  @ObservationIgnored public var onCompleted: ((Workspace) -> Void)?
  @ObservationIgnored private var busy: [String: Task<URL, Error>] = [:]
  @ObservationIgnored private var revoked: [String: Int] = [:]
  @ObservationIgnored private var clearEpoch = 0
  @ObservationIgnored private var knownSizes: [String: Int64] = [:]
  @ObservationIgnored private var free = 5
  @ObservationIgnored private var line: [(first: Bool, go: CheckedContinuation<Void, Never>)] = []
  @ObservationIgnored private var download: Task<Void, Never>?

  init(folder: URL) {
    self.folder = folder
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var f = folder, v = URLResourceValues()
    v.isExcludedFromBackup = true  // the Mac has all of it
    try? f.setResourceValues(v)
  }

  public nonisolated static let small = 480

  public nonisolated static func key(_ media: String, _ width: Int?) -> String {
    guard let width else { return media }
    return "\((media as NSString).deletingPathExtension)-\(width).jpg"
  }
  private func name(_ media: String, _ width: Int?) -> String { Files.key(media, width) }
  private func place(_ media: String, _ width: Int?) -> URL { folder.appendingPathComponent(name(media, width)) }

  /// The capture, when it is on this phone.
  public func local(_ c: Capture, width: Int? = nil) -> URL? {
    guard Remote.isMedia(c.media) else { return nil }
    let u = place(c.media, width)
    return FileManager.default.fileExists(atPath: u.path) ? u : nil
  }

  public func isComplete(_ c: Capture) -> Bool { local(c) != nil && local(c, width: Files.small) != nil }
  public func hasAnyLocal(_ c: Capture) -> Bool { local(c) != nil || local(c, width: Files.small) != nil }

  /// All relative file keys (original and preview) that belong to a version's captures.
  nonisolated static func mediaKeys(for ws: Workspace) -> Set<String> {
    var out: Set<String> = []
    for c in ws.screens.flatMap(\.captures) where Remote.isMedia(c.media) {
      out.insert(key(c.media, nil))
      out.insert(key(c.media, small))
    }
    return out
  }

  /// The capture, from the Mac when it is not here yet. Asking twice fetches once. `first` jumps the line, for what is on show.
  public func get(_ c: Capture, width: Int? = nil, first: Bool = true) async throws -> URL {
    if let u = local(c, width: width) { return u }
    guard let link else { throw Away(.unreachable, "Connect to your Mac to download it.") }
    guard Remote.isMedia(c.media) else { throw Link.Failed(status: 404, text: "This file is no longer there.") }
    let key = name(c.media, width), to = place(c.media, width), media = c.media, sha = c.sha
    if let t = busy[key] { return try await t.value }
    let mark = revoked[key, default: 0], epoch = clearEpoch
    let t = Task { () throws -> URL in
      await take(first)
      defer { give() }
      let got = try await link.fetch(media, width: width)
      let ok = try await Task.detached(priority: .userInitiated) {
        // The name says what is inside. A download that was cut short does not match.
        if width == nil, try !Files.matches(got, sha) { throw URLError(.cannotDecodeRawData) }
        return true
      }.value
      guard ok, !Task.isCancelled, self.clearEpoch == epoch, self.revoked[key, default: 0] == mark else {
        try? FileManager.default.removeItem(at: got)
        throw CancellationError()
      }
      let movedBytes = try await Task.detached(priority: .userInitiated) { () -> Int64? in
        let n = (try? got.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.moveItem(at: got, to: to)
        return n
      }.value
      if self.clearEpoch != epoch || self.revoked[key, default: 0] != mark || Task.isCancelled {
        try? FileManager.default.removeItem(at: to)
        throw CancellationError()
      }
      if let movedBytes { self.knownSizes[key] = movedBytes }
      return to
    }
    busy[key] = t
    defer { if busy[key] == t { busy[key] = nil } }
    let u = try await t.value
    arrivals += 1
    onFileSaved?(key)
    return u
  }

  private func take(_ first: Bool) async {
    if free > 0 { free -= 1; return }
    await withCheckedContinuation { line.append((first, $0)) }
  }
  private func give() {
    guard !line.isEmpty else { free += 1; return }
    line.remove(at: line.firstIndex { $0.first } ?? 0).go.resume()
  }

  nonisolated static func matches(_ u: URL, _ sha: String) throws -> Bool {
    let f = try FileHandle(forReadingFrom: u)
    defer { try? f.close() }
    var h = SHA256()
    while let d = try f.read(upToCount: 1 << 20), !d.isEmpty { h.update(data: d) }
    return h.finalize().map { String(format: "%02x", $0) }.joined() == sha
  }

  // MARK: sizing

  /// Free space on this iPhone that can hold downloads.
  public func availableSpace() -> Int64? {
    let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
    if let n = values?.volumeAvailableCapacityForImportantUsage, n > 0 { return n }
    return values?.volumeAvailableCapacity.map(Int64.init)
  }

  /// Measures how much more space downloading `ws` will need, counting each missing file once.
  public func estimate(_ ws: Workspace) async -> Estimate {
    let captures = ws.screens.flatMap(\.captures)
    let complete = captures.filter(isComplete).count
    let missingCaps = captures.filter { !isComplete($0) }
    let missingVideos = missingCaps.filter { $0.kind == .video }.count
    let hasLocalPreviews = captures.contains { local($0, width: Files.small) != nil }

    // Deduplicate missing file variants by relative key.
    var seen: Set<String> = []
    var missingFull: [(key: String, media: String, bytes: Int64?)] = []
    var missingSmall: [(key: String, media: String, fullBytes: Int64?, bytes: Int64?)] = []

    for c in captures where Remote.isMedia(c.media) {
      let fk = name(c.media, nil)
      if let b = c.bytes { knownSizes[fk] = b }
      if local(c) == nil, seen.insert(fk).inserted {
        missingFull.append((fk, c.media, c.bytes ?? knownSizes[fk]))
      }
      let sk = name(c.media, Files.small)
      if let sb = c.smallBytes { knownSizes[sk] = sb }
      if local(c, width: Files.small) == nil, seen.insert(sk).inserted {
        missingSmall.append((sk, c.media, c.bytes ?? knownSizes[fk], c.smallBytes ?? knownSizes[sk]))
      }
    }

    if missingFull.isEmpty, missingSmall.isEmpty {
      return Estimate(
        bytes: 0, estimated: false, missingCaptures: 0, missingVideos: 0,
        totalCaptures: captures.count, completeCaptures: complete,
        hasLocalPreviews: hasLocalPreviews, availableBytes: availableSpace())
    }

    var resolved = knownSizes
    var unknownFull = missingFull.filter { $0.bytes == nil }
    var unknownSmall = missingSmall.filter { $0.bytes == nil }
    var estimated = false
    var missingFullFailed = false

    if let link {
      // Fetch missing original sizes via HEAD (only needed when talking to an older Mac).
      if !unknownFull.isEmpty {
        let fetched = await headSizes(link: link, items: unknownFull.map { ($0.key, $0.media, nil) }, limit: 6)
        for (k, v) in fetched { resolved[k] = v; knownSizes[k] = v }
      }
      // Fetch missing preview sizes when count is modest; estimate previews on very large sets to stay quick.
      if !unknownSmall.isEmpty {
        if unknownSmall.count <= 24 {
          let fetched = await headSizes(link: link, items: unknownSmall.map { ($0.key, $0.media, Optional(Files.small)) }, limit: 4)
          for (k, v) in fetched { resolved[k] = v; knownSizes[k] = v }
        } else {
          estimated = true
        }
      }
    }

    var totalBytes: Int64 = 0
    var fullByMedia: [String: Int64] = [:]
    for item in missingFull {
      if let b = item.bytes ?? resolved[item.key] {
        totalBytes += b
        fullByMedia[item.media] = b
      } else {
        missingFullFailed = true
      }
    }

    if !missingFullFailed {
      for item in missingSmall {
        if let b = item.bytes ?? resolved[item.key] {
          totalBytes += b
        } else {
          // Conservative preview size when unmeasured (~45 KB, never larger than the original).
          let cap = item.fullBytes ?? fullByMedia[item.media] ?? 45_000
          totalBytes += min(cap, 45_000)
          estimated = true
        }
      }
    }

    unknownFull = []
    unknownSmall = []
    _ = (unknownFull, unknownSmall)

    return Estimate(
      bytes: missingFullFailed ? nil : totalBytes,
      estimated: estimated,
      missingCaptures: missingCaps.count,
      missingVideos: missingVideos,
      totalCaptures: captures.count,
      completeCaptures: complete,
      hasLocalPreviews: hasLocalPreviews,
      availableBytes: availableSpace())
  }

  private func headSizes(link: Link, items: [(key: String, media: String, width: Int?)], limit: Int) async -> [String: Int64] {
    await withTaskGroup(of: (String, Int64?).self) { g in
      var next = items.makeIterator()
      func one() {
        guard let item = next.next() else { return }
        g.addTask {
          let n = try? await link.size(item.media, width: item.width)
          return (item.key, n)
        }
      }
      for _ in 0..<min(limit, items.count) { one() }
      var out: [String: Int64] = [:]
      for await (k, v) in g {
        if Task.isCancelled { g.cancelAll(); break }
        if let v { out[k] = v }
        one()
      }
      return out
    }
  }

  // MARK: a whole version

  private func needed(_ ws: Workspace) -> [(Capture, Int?)] {
    let all = ws.screens.flatMap(\.captures)
    var seen: Set<String> = []
    var out: [(Capture, Int?)] = []
    for (c, w) in all.map({ ($0, Optional(Files.small)) }) + all.map({ ($0, nil) }) {
      let k = name(c.media, w)
      if seen.insert(k).inserted { out.append((c, w)) }
    }
    return out
  }
  /// What is still missing.
  public func missing(_ ws: Workspace) -> [Capture] { ws.screens.flatMap(\.captures).filter { !isComplete($0) } }

  /// Active or paused transfer for `versionId`, if any.
  public func transfer(for versionId: String) -> Progress? {
    if let p = progress, p.versionId == versionId, !p.finished { return p }
    return paused[versionId]
  }

  /// All unfinished transfers (active first, then paused).
  public var activeTransfers: [Progress] {
    var out: [Progress] = []
    if let p = progress, !p.finished { out.append(p) }
    for p in paused.values.sorted(by: { $0.versionId < $1.versionId }) where p.versionId != progress?.versionId {
      out.append(p)
    }
    return out
  }

  public func download(_ ws: Workspace) {
    // Preserve an unfinished previous transfer as paused rather than discarding its resume state.
    if let old = progress, !old.finished, old.versionId != ws.version.id {
      var kept = old
      kept.paused = true
      paused[old.versionId] = kept
    }
    paused.removeValue(forKey: ws.version.id)
    download?.cancel()
    let captures = ws.screens.flatMap(\.captures)
    guard !captures.isEmpty else { progress = nil; return }
    onDownloadStart?(ws)

    // Precompute O(1) incremental completion tracking instead of rescanning every capture per file.
    var missingPerCapture: [String: Int] = [:]
    var capturesByKey: [String: [String]] = [:]
    var doneNow = 0
    for c in captures {
      let fk = name(c.media, nil), sk = name(c.media, Files.small)
      let fMiss = local(c) == nil, sMiss = local(c, width: Files.small) == nil
      let m = (fMiss ? 1 : 0) + (sMiss ? 1 : 0)
      if m == 0 {
        doneNow += 1
      } else {
        missingPerCapture[c.id] = m
        if fMiss { capturesByKey[fk, default: []].append(c.id) }
        if sMiss { capturesByKey[sk, default: []].append(c.id) }
      }
    }

    let all = needed(ws)
    progress = Progress(versionId: ws.version.id, done: doneNow, total: captures.count)
    let todo = all.filter { local($0.0, width: $0.1) == nil }
    if todo.isEmpty {
      progress?.done = captures.count
      onDownloadFinished?(ws)
      onCompleted?(ws)
      arrivals += 1
      return
    }
    download = Task { [weak self] in
      var failed: Error?
      var remaining = missingPerCapture
      await withTaskGroup(of: (key: String, error: Error?).self) { g in
        var next = todo.makeIterator()
        func one() {
          guard let (c, w) = next.next() else { return }
          let k = Files.key(c.media, w)
          g.addTask { [weak self] in
            do { _ = try await self?.get(c, width: w, first: false); return (k, nil) } catch { return (k, error) }
          }
        }
        for _ in 0..<3 { one() }
        for await res in g {
          if Task.isCancelled { g.cancelAll(); break }
          if let e = res.error {
            if e is CancellationError { continue }
            failed = e
            if (e as NSError).domain == NSCocoaErrorDomain || !(e is Link.Failed) { g.cancelAll(); break }  // no room, or no Mac
          } else if let self {
            var completedNow = 0
            for cid in capturesByKey[res.key] ?? [] {
              if let left = remaining[cid], left > 0 {
                let nextLeft = left - 1
                remaining[cid] = nextLeft
                if nextLeft == 0 { completedNow += 1 }
              }
            }
            if completedNow > 0 { self.progress?.done += completedNow }
          }
          one()
        }
      }
      guard let self, !Task.isCancelled else { return }
      if let failed {
        let full = (failed as NSError).domain == NSCocoaErrorDomain && (failed as NSError).code == NSFileWriteOutOfSpaceError || (failed as? URLError)?.code == .cannotWriteToFile
        self.progress?.paused = true
        self.progress?.problem = full ? "Make room on this iPhone to finish the download." : failed is Link.Failed ? failed.localizedDescription : "The download goes on when your Mac is back."
      } else if self.progress?.finished == true {
        self.onDownloadFinished?(ws)
        self.onCompleted?(ws)
      }
    }
  }
  public func pause() {
    download?.cancel()
    progress?.paused = true
    progress?.problem = nil
  }
  public func cancelDownload(versionId: String) {
    if progress?.versionId == versionId {
      stopDownload()
    } else {
      paused.removeValue(forKey: versionId)
    }
  }
  public func stopDownload() {
    download?.cancel()
    progress = nil
    if let next = paused.values.sorted(by: { $0.versionId < $1.versionId }).first {
      paused.removeValue(forKey: next.versionId)
      progress = next
    }
  }
  public func stopAllDownloads() {
    download?.cancel()
    progress = nil
    paused = [:]
  }

  // MARK: tidying up

  /// Drops the files of screens that are gone from the Mac. `used` is every capture any stored version still has.
  func prune(keeping used: Set<String>) {
    let folder = folder
    Task.detached(priority: .utility) {
      let stems = Set(used.map { ($0 as NSString).deletingPathExtension })
      for u in Files.all(folder) {
        let short = u.deletingPathExtension().lastPathComponent, stem = short.split(separator: "-").first.map(String.init) ?? short
        if !stems.contains("\(u.deletingLastPathComponent().lastPathComponent)/\(stem)") { try? FileManager.default.removeItem(at: u) }
      }
    }
  }
  nonisolated static func all(_ folder: URL) -> [URL] {
    let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
    return (walk?.compactMap { $0 as? URL } ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
  }
  /// Relative file keys and their sizes on disk.
  nonisolated static func fileSizes(in folder: URL) -> [String: Int64] {
    var out: [String: Int64] = [:]
    for u in all(folder) {
      let key = "\(u.deletingLastPathComponent().lastPathComponent)/\(u.lastPathComponent)"
      out[key] = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    return out
  }
  /// Bytes the captures take on this phone.
  public func size() async -> Int64 {
    let folder = folder
    return await Task.detached(priority: .utility) { Files.all(folder).reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } }.value
  }
  /// Removes specific relative media keys, preventing in-flight fetches from writing them back.
  func remove(keys: Set<String>) async -> (freed: Int64, failedKeys: Set<String>, deletedKeys: Set<String>) {
    guard !keys.isEmpty else { return (0, [], []) }
    for k in keys {
      revoked[k, default: 0] += 1
      busy[k]?.cancel()
      busy[k] = nil
    }
    let folder = folder
    let result = await Task.detached(priority: .userInitiated) { () -> (Int64, Set<String>, Set<String>) in
      var freed: Int64 = 0, failed: Set<String> = [], deleted: Set<String> = []
      for k in keys {
        let u = folder.appendingPathComponent(k)
        guard FileManager.default.fileExists(atPath: u.path) else { continue }
        let n = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        do {
          try FileManager.default.removeItem(at: u)
          freed += n
          deleted.insert(k)
        } catch { failed.insert(k) }
      }
      return (freed, failed, deleted)
    }.value
    arrivals += 1
    return result
  }
  /// Removes all cached and downloaded media on this iPhone.
  @discardableResult
  public func removeAllVerified() async -> (freed: Int64, failedKeys: Set<String>, deletedKeys: Set<String>) {
    stopAllDownloads()
    clearEpoch += 1
    let keys = Set(busy.keys)
    for k in keys {
      revoked[k, default: 0] += 1
      busy[k]?.cancel()
      busy[k] = nil
    }
    let folder = folder
    let result = await Task.detached(priority: .userInitiated) { () -> (Int64, Set<String>, Set<String>) in
      var freed: Int64 = 0, failed: Set<String> = [], deleted: Set<String> = []
      for u in Files.all(folder) {
        let k = "\(u.deletingLastPathComponent().lastPathComponent)/\(u.lastPathComponent)"
        let n = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        do {
          try FileManager.default.removeItem(at: u)
          freed += n
          deleted.insert(k)
        } catch { failed.insert(k) }
      }
      for u in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
        if ((try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []).isEmpty { try? FileManager.default.removeItem(at: u) }
      }
      return (freed, failed, deleted)
    }.value
    arrivals += 1
    return result
  }
  public func removeAll() {
    stopAllDownloads()
    clearEpoch += 1
    for (k, t) in busy {
      revoked[k, default: 0] += 1
      t.cancel()
    }
    busy = [:]
    for u in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: u) }
    arrivals += 1
  }
}
