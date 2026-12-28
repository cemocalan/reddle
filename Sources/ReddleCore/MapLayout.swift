import CoreGraphics
import Foundation

/// Where everything sits on the map, in map points. Rows of screens, one row per flow.
public struct MapLayout {
  public struct Wire {
    public var id: String
    public var path: CGPath
    public var end: CGPoint
    /// Direction of travel at the end, in radians.
    public var angle: CGFloat
    public var label: String
    public var labelAt: CGPoint
    public var labelRoom: CGFloat
    public var from, to: String
  }
  public struct Heading { public var id: String?; public var name: String; public var at: CGPoint; public var top: CGFloat; public var middle: CGFloat }

  public var nodes: [String: CGRect] = [:]
  public var order: [String] = []
  /// Width a caption can take before it runs into the next node.
  public var room: [String: CGFloat] = [:]
  public var headings: [Heading] = []
  public var wires: [Wire] = []
  public var bounds = CGRect(x: 0, y: 0, width: 400, height: 300)

  public static let gap: CGFloat = 136, rowGap: CGFloat = 128

  public static func isLong(_ c: Capture) -> Bool { c.width > 0 && Double(c.height) / Double(c.width) > 2.6 }

  public static func size(_ s: Screen) -> CGSize {
    switch s.kind {
    case .step: return CGSize(width: 176, height: 64)
    case .decision: return CGSize(width: 176, height: 96)
    case .screen:
      guard let c = s.latest, c.width > 0, c.height > 0 else { return CGSize(width: 166, height: 240) }
      if isLong(c) { return CGSize(width: 166, height: 360) }
      let a = CGFloat(c.aspect)
      let box = a < 1 ? CGSize(width: 166, height: 360) : CGSize(width: 396, height: 290)
      let w = min(box.width, box.height * a)
      return CGSize(width: w, height: w / a)
    }
  }

  public init(_ ws: Workspace?) {
    guard let ws, !ws.screens.isEmpty else { return }
    order = ws.screens.map(\.id)
    var rows: [(id: String?, name: String, screens: [Screen])] = ws.flows.map { f in (f.id, f.name, ws.screens.filter { $0.flowId == f.id }) }
      .filter { !$0.screens.isEmpty }
    let loose = ws.screens.filter { $0.flowId == nil }
    if !loose.isEmpty { rows.append((nil, rows.isEmpty ? "" : "Other screens", loose)) }

    // Which links need to go over the top of a row, and in which lane.
    var place: [String: (row: Int, col: Int)] = [:]
    for (r, row) in rows.enumerated() { for (c, s) in row.screens.enumerated() { place[s.id] = (r, c) } }
    var lanes: [String: Int] = [:]
    var used: [Int: [[ClosedRange<Int>]]] = [:]
    for l in ws.links.sorted(by: { span($0, place) < span($1, place) }) {
      guard let a = place[l.fromId], let b = place[l.toId], a.row == b.row, b.col != a.col + 1 else { continue }
      let range = min(a.col, b.col)...max(a.col, b.col)
      var taken = used[a.row] ?? []
      let lane = taken.firstIndex { $0.allSatisfy { !$0.overlaps(range) || $0.upperBound == range.lowerBound || $0.lowerBound == range.upperBound } } ?? taken.count
      if lane == taken.count { taken.append([]) }
      taken[lane].append(range)
      used[a.row] = taken
      lanes[l.id] = lane
    }

    var y: CGFloat = 0
    for (r, row) in rows.enumerated() {
      let laneRoom = used[r].map { CGFloat($0.count) * 22 + 14 } ?? 0
      let top = y + 48 + laneRoom
      let height = row.screens.map { MapLayout.size($0).height }.max() ?? 0
      if !row.name.isEmpty { headings.append(Heading(id: row.id, name: row.name, at: CGPoint(x: 0, y: y), top: top, middle: top + height / 2)) }
      var x: CGFloat = 0
      for s in row.screens {
        let size = MapLayout.size(s)
        // Nodes without a picture sit on the row's middle line, where the wires run.
        let dy = s.kind == .screen ? 0 : max(0, (height - size.height) / 2)
        var rect = CGRect(x: x, y: top + dy, width: size.width, height: size.height)
        if let px = s.x, let py = s.y { rect.origin = CGPoint(x: px, y: py) }
        nodes[s.id] = rect
        if s.id != row.screens.last?.id { room[s.id] = size.width + MapLayout.gap }
        x += size.width + MapLayout.gap
      }
      y = top + height + MapLayout.rowGap
    }

    var all = CGRect.null
    for r in nodes.values { all = all.union(r.insetBy(dx: -12, dy: -12).union(CGRect(x: r.minX, y: r.maxY, width: r.width, height: 34))) }
    for h in headings { all = all.union(CGRect(x: h.at.x, y: h.at.y, width: 160, height: 24)) }
    bounds = all

    for l in ws.links {
      guard let a = nodes[l.fromId], let b = nodes[l.toId], l.fromId != l.toId else { continue }
      wires.append(MapLayout.wire(l, a, b, place[l.fromId]!, place[l.toId]!, lane: lanes[l.id], rowTop: { row in
        rows[row].screens.compactMap { nodes[$0.id]?.minY }.min() ?? 0
      }))
    }
  }

  private static func wire(
    _ l: ScreenLink, _ a: CGRect, _ b: CGRect, _ pa: (row: Int, col: Int), _ pb: (row: Int, col: Int), lane: Int?, rowTop: (Int) -> CGFloat
  ) -> Wire {
    let p = CGMutablePath()
    let clear: CGFloat = 7
    if let lane {
      // Up from the top of one screen, along a lane above the row, down to the other.
      let y = rowTop(pa.row) - 24 - CGFloat(lane) * 22
      let right = b.midX > a.midX
      let s = CGPoint(x: a.midX + (right ? 14 : -14), y: a.minY), e = CGPoint(x: b.midX + (right ? -14 : 14), y: b.minY - clear)
      let k: CGFloat = min(12, abs(e.x - s.x) / 2, max(4, s.y - y))
      p.move(to: s)
      p.addArc(tangent1End: CGPoint(x: s.x, y: y), tangent2End: CGPoint(x: e.x, y: y), radius: k)
      p.addArc(tangent1End: CGPoint(x: e.x, y: y), tangent2End: e, radius: k)
      p.addLine(to: e)
      return Wire(id: l.id, path: p, end: e, angle: .pi / 2, label: l.label, labelAt: CGPoint(x: (s.x + e.x) / 2, y: y), labelRoom: abs(e.x - s.x) - 30, from: l.fromId, to: l.toId)
    }
    if pa.row == pb.row {
      let s = CGPoint(x: a.maxX, y: a.midY), e = CGPoint(x: b.minX - clear, y: b.midY)
      p.move(to: s)
      if abs(s.y - e.y) < 2 {
        p.addLine(to: e)
      } else {
        let m = (s.x + e.x) / 2
        p.addCurve(to: e, control1: CGPoint(x: m, y: s.y), control2: CGPoint(x: m, y: e.y))
      }
      return Wire(id: l.id, path: p, end: e, angle: 0, label: l.label, labelAt: CGPoint(x: (s.x + e.x) / 2, y: (s.y + e.y) / 2 - 12), labelRoom: gap - 16, from: l.fromId, to: l.toId)
    }
    let down = pb.row > pa.row
    let s = CGPoint(x: a.midX, y: down ? a.maxY + 30 : a.minY), e = CGPoint(x: b.midX, y: down ? b.minY - clear : b.maxY + 30 + clear)
    let m = (s.y + e.y) / 2
    p.move(to: s)
    p.addCurve(to: e, control1: CGPoint(x: s.x, y: m), control2: CGPoint(x: e.x, y: m))
    return Wire(id: l.id, path: p, end: e, angle: down ? .pi / 2 : -.pi / 2, label: l.label, labelAt: CGPoint(x: (s.x + e.x) / 2, y: m), labelRoom: 200, from: l.fromId, to: l.toId)
  }
}

private func span(_ l: ScreenLink, _ place: [String: (row: Int, col: Int)]) -> Int {
  abs((place[l.fromId]?.col ?? 0) - (place[l.toId]?.col ?? 0))
}
