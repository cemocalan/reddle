import Foundation

public enum NoteFilter: String, CaseIterable, Codable, Sendable { case all = "All", open = "Open", resolved = "Resolved", closed = "Closed" }

/// What the strip shows for one screen.
public enum Standing: Sendable { case unreviewed, good, needsWork, fix }

extension Workspace {
  /// Screens in review order. Steps and decisions only appear on the map.
  public var reviewable: [Screen] { screens.filter { $0.kind == .screen && !$0.captures.isEmpty } }
  public func screen(_ id: String?) -> Screen? { screens.first { $0.id == id } }
  public func note(_ id: String?) -> Note? { notes.first { $0.id == id } }
  public func flow(of s: Screen?) -> Flow? { flows.first { $0.id == s?.flowId } }
  public func notes(on screenId: String) -> [Note] { notes.filter { $0.screenId == screenId } }

  public func standing(_ s: Screen) -> Standing {
    let mine = notes(on: s.id)
    if mine.contains(where: { $0.status == .resolved }) { return .fix }
    if s.verdict == .needsWork || mine.contains(where: \.needsAgent) { return .needsWork }
    return s.verdict == .good ? .good : .unreviewed
  }

  public func target(of n: Note) -> String {
    switch n.target {
    case .screen: screen(n.screenId)?.fullTitle ?? "Screen"
    case .flow: flows.first { $0.id == n.flowId }?.name ?? "Flow"
    case .link: links.first { $0.id == n.linkId }.map(name) ?? "Link"
    case .version: "\(project.name) \(version.name)"
    }
  }
  public func name(of l: ScreenLink) -> String {
    guard let a = screen(l.fromId), let b = screen(l.toId) else { return "Link" }
    return l.label.isEmpty ? "\(a.fullTitle) \u{2192} \(b.fullTitle)" : "Link \u{00B7} \(l.label)"
  }

  /// Which part of a video a note is about. Nil for stills.
  public func scope(of n: Note) -> String? {
    if n.time != nil { return Store.times(of: n).joined(separator: "\u{2013}") }
    return screen(n.screenId)?.captures.first { $0.id == n.captureId }?.kind == .video ? "Whole clip" : nil
  }

  /// Version notes first, then by flow and screen, links after the screen they start from.
  public func ordered(_ notes: [Note]) -> [Note] {
    var rank: [String: Double] = [:]
    for (i, s) in screens.enumerated() { rank[s.id] = Double(i) }
    for f in flows { rank[f.id] = (screens.firstIndex { $0.flowId == f.id }.map(Double.init) ?? 1e6) - 0.5 }
    for l in links { rank[l.id] = (rank[l.fromId] ?? 1e6) + 0.5 }
    func key(_ n: Note) -> (Double, Double, Int64) { ((n.screenId ?? n.flowId ?? n.linkId).flatMap { rank[$0] } ?? -1, n.time ?? -1, n.createdAt) }
    return notes.sorted { key($0) < key($1) }
  }

  /// `started` is a note that is just being written, which shows while it is still empty.
  public func notes(for f: NoteFilter, started: String? = nil) -> [Note] {
    ordered(
      notes.filter { n in
        if n.isEmpty { return n.id == started && f == .all }
        switch f {
        case .all: return n.status != .closed
        case .open: return n.needsAgent
        case .resolved: return n.status == .resolved
        case .closed: return n.status == .closed
        }
      })
  }
}
