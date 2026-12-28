import Foundation

// Every record has a short text id: p1 project, v1 version, f1 flow, s1 screen,
// c1 capture, l1 link, n1 note, r1 reply, h1 handoff. Agents type these, so they stay short.

public enum Verdict: String, Codable, CaseIterable, Sendable { case unreviewed, good, needsWork = "needs_work" }
public enum NoteStatus: String, Codable, CaseIterable, Sendable { case open, inProgress = "in_progress", resolved, closed }
public enum ScreenKind: String, Codable, Sendable { case screen, step, decision }
public enum CaptureKind: String, Codable, Sendable { case image, video }
public enum NoteTarget: String, Codable, Sendable { case screen, flow, link, version }

public struct URect: Codable, Equatable, Sendable {
  public var x, y, w, h: Double
  public init(x: Double, y: Double, w: Double, h: Double) { (self.x, self.y, self.w, self.h) = (x, y, w, h) }
  public var maxX: Double { x + w }
  public var maxY: Double { y + h }
  public var midX: Double { x + w / 2 }
  public var midY: Double { y + h / 2 }
  public func union(_ o: URect) -> URect {
    let l = min(x, o.x), t = min(y, o.y)
    return URect(x: l, y: t, w: max(maxX, o.maxX) - l, h: max(maxY, o.maxY) - t)
  }
  public func intersects(_ o: URect) -> Bool { x <= o.maxX && o.x <= maxX && y <= o.maxY && o.y <= maxY }
  public func inset(_ dx: Double, _ dy: Double) -> URect { URect(x: x + dx, y: y + dy, w: w - 2 * dx, h: h - 2 * dy) }
}

public struct Pt: Codable, Equatable, Sendable {
  public var x, y: Double
  public init(_ x: Double, _ y: Double) { (self.x, self.y) = (x, y) }
  public init(from d: Decoder) throws {
    var c = try d.unkeyedContainer()
    x = try c.decode(Double.self)
    y = try c.decode(Double.self)
  }
  public func encode(to e: Encoder) throws {
    var c = e.unkeyedContainer()
    try c.encode((x * 1e5).rounded() / 1e5)
    try c.encode((y * 1e5).rounded() / 1e5)
  }
}

/// A shape the reviewer drew. Coordinates are fractions of the capture, 0 to 1, from the top left.
public enum Mark: Equatable, Sendable {
  case point(Pt)
  case box(URect)
  case ellipse(URect)
  case arrow(from: Pt, to: Pt)
  case pen([Pt])

  public var name: String {
    switch self {
    case .point: "point"
    case .box: "box"
    case .ellipse: "ellipse"
    case .arrow: "arrow"
    case .pen: "pen"
    }
  }

  public var bounds: URect {
    switch self {
    case .point(let p): return URect(x: p.x, y: p.y, w: 0, h: 0)
    case .box(let r), .ellipse(let r): return r
    case .arrow(let a, let b):
      return URect(x: min(a.x, b.x), y: min(a.y, b.y), w: abs(a.x - b.x), h: abs(a.y - b.y))
    case .pen(let pts):
      guard let f = pts.first else { return URect(x: 0, y: 0, w: 0, h: 0) }
      return pts.reduce(URect(x: f.x, y: f.y, w: 0, h: 0)) { $0.union(URect(x: $1.x, y: $1.y, w: 0, h: 0)) }
    }
  }

  /// What the mark is about. An arrow points at its tip.
  public var focus: URect {
    if case .arrow(_, let tip) = self { return URect(x: tip.x, y: tip.y, w: 0, h: 0) }
    return bounds
  }

  public func moved(dx: Double, dy: Double) -> Mark {
    func m(_ p: Pt) -> Pt { Pt(p.x + dx, p.y + dy) }
    func m(_ r: URect) -> URect { URect(x: r.x + dx, y: r.y + dy, w: r.w, h: r.h) }
    switch self {
    case .point(let p): return .point(m(p))
    case .box(let r): return .box(m(r))
    case .ellipse(let r): return .ellipse(m(r))
    case .arrow(let a, let b): return .arrow(from: m(a), to: m(b))
    case .pen(let pts): return .pen(pts.map(m))
    }
  }
}

extension Mark: Codable {
  enum Keys: String, CodingKey { case type, x, y, w, h, x1, y1, x2, y2, points }
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: Keys.self)
    // Far outside of the capture a number means nothing, and a huge one cannot become a pixel.
    func near(_ v: Double) -> Double { min(max(v, -1), 2) }
    func n(_ k: Keys) throws -> Double { near(try c.decode(Double.self, forKey: k)) }
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "point": self = .point(Pt(try n(.x), try n(.y)))
    case "box": self = .box(URect(x: try n(.x), y: try n(.y), w: try n(.w), h: try n(.h)))
    case "ellipse": self = .ellipse(URect(x: try n(.x), y: try n(.y), w: try n(.w), h: try n(.h)))
    case "arrow": self = .arrow(from: Pt(try n(.x1), try n(.y1)), to: Pt(try n(.x2), try n(.y2)))
    case "pen": self = .pen(try c.decode([Pt].self, forKey: .points).map { Pt(near($0.x), near($0.y)) })
    default: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown mark type \(type)")
    }
  }
  public func encode(to e: Encoder) throws {
    var c = e.container(keyedBy: Keys.self)
    func put(_ v: Double, _ k: Keys) throws { try c.encode((v * 1e5).rounded() / 1e5, forKey: k) }
    try c.encode(name, forKey: .type)
    switch self {
    case .point(let p): try put(p.x, .x); try put(p.y, .y)
    case .box(let r), .ellipse(let r): try put(r.x, .x); try put(r.y, .y); try put(r.w, .w); try put(r.h, .h)
    case .arrow(let a, let b): try put(a.x, .x1); try put(a.y, .y1); try put(b.x, .x2); try put(b.y, .y2)
    case .pen(let pts): try c.encode(pts, forKey: .points)
    }
  }
}

/// A UI element an agent described when it captured the screen. Rect in fractions.
public struct Element: Codable, Equatable, Sendable {
  public var label: String
  public var source: String?
  public var selector: String?
  public var x, y, w, h: Double
  public var rect: URect { URect(x: x, y: y, w: w, h: h) }
}

public struct TextLine: Codable, Equatable, Sendable {
  public var text: String
  public var x, y, w, h: Double
  public var rect: URect { URect(x: x, y: y, w: w, h: h) }
}

public struct Project: Codable, Identifiable, Equatable, Sendable {
  public var id, slug, name, description: String
  public var sort: Double
  public var createdAt, updatedAt: Int64
  public var archivedAt, deletedAt: Int64?
}

public struct Version: Codable, Identifiable, Equatable, Sendable {
  public var id, projectId, name, description: String
  public var sort: Double
  public var createdAt, updatedAt: Int64
  public var archivedAt, deletedAt: Int64?
  /// Where agents worked when they added screens, latest last. Empty when nobody knows.
  public var places: [Place] = []
}

public struct Flow: Codable, Identifiable, Equatable, Sendable {
  public var id, versionId, key, name, description: String
  public var sort: Double
  public var createdAt, updatedAt: Int64
  public var archivedAt, deletedAt: Int64?
}

public struct Capture: Codable, Identifiable, Equatable, Sendable {
  public var id, screenId: String
  public var kind: CaptureKind
  /// Absolute path of the stored file.
  public var file: String
  public var label: String
  public var width, height: Int
  public var duration: Double?
  public var sha: String
  public var elements: [Element]
  public var sort: Double
  public var author: String
  public var createdAt: Int64
  public var archivedAt: Int64?
  /// File size in bytes on the Mac, filled in when sending to the phone.
  public var bytes: Int64? = nil
  /// Size of the 480-wide preview on the Mac, when already made.
  public var smallBytes: Int64? = nil
  public var aspect: Double { height > 0 ? Double(width) / Double(height) : 1 }
}

public struct Screen: Codable, Identifiable, Equatable, Sendable {
  public var id, versionId: String
  public var flowId: String?
  public var key: String
  public var kind: ScreenKind
  public var title, state, description, device, source: String
  public var tags: [String]
  public var sort: Double
  public var x, y: Double?
  public var verdict: Verdict
  public var verdictAt: Int64?
  public var createdAt, updatedAt: Int64
  public var archivedAt, deletedAt: Int64?
  /// Oldest first. The last is "after", the one before it is "before".
  public var captures: [Capture]
  public var latest: Capture? { captures.last }
  public var previous: Capture? { captures.count > 1 ? captures[captures.count - 2] : nil }
  public var fullTitle: String { state.isEmpty ? title : "\(title), \(state)" }
}

public struct ScreenLink: Codable, Identifiable, Equatable, Sendable {
  public var id, versionId, fromId, toId, label: String
  public var createdAt, updatedAt: Int64
  public var archivedAt: Int64?
}

public struct Reply: Codable, Identifiable, Equatable, Sendable {
  public var id, noteId, author, body: String
  public var createdAt: Int64
}

public struct Note: Codable, Identifiable, Equatable, Sendable {
  public var id, versionId: String
  public var target: NoteTarget
  public var screenId, flowId, linkId: String?
  /// The capture the marks were drawn on.
  public var captureId: String?
  /// The capture that shows the fix, once an agent attached one.
  public var fixCaptureId: String?
  public var body: String
  public var marks: [Mark]
  /// Seconds into the video. A note on a video without a time is about the whole clip.
  public var time: Double?
  /// Set when the note is about a stretch that starts at `time`.
  public var until: Double?
  /// The frame the marks were drawn on, when that is not the start of the stretch.
  public var markedAt: Double?
  public var status: NoteStatus
  /// "reviewer", or the name of the agent that wrote it.
  public var author: String
  public var assignee: String
  public var createdAt, updatedAt: Int64
  /// Last time the reviewer changed the note. Agent activity does not move it.
  public var reviewerAt: Int64
  public var handedOffAt: Int64?
  public var archivedAt: Int64?
  public var replies: [Reply]

  /// The frame to look at: where the marks were drawn, else the start.
  public var shownAt: Double? { markedAt ?? time }

  public var isEmpty: Bool { body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && marks.isEmpty }
  /// Still needs an agent, and the reviewer touched it since it was last handed off.
  public var isChanged: Bool { (status == .open || status == .inProgress) && reviewerAt > (handedOffAt ?? 0) }
  public var needsAgent: Bool { status == .open || status == .inProgress }
}

public struct Handoff: Codable, Identifiable, Equatable, Sendable {
  public var id, versionId, scope: String
  public var noteIds: [String]
  public var dir, author: String
  public var createdAt: Int64
}

public struct Workspace: Codable, Equatable, Sendable {
  public var project: Project
  public var version: Version
  public var flows: [Flow]
  /// In review order: by flow, then by position in the flow. Screens without a flow come last.
  public var screens: [Screen]
  public var links: [ScreenLink]
  public var notes: [Note]
  public var lastHandoff: Handoff?
}

public struct VersionSummary: Codable, Identifiable, Equatable, Sendable {
  public var version: Version
  public var screens, reviewed, needsWork, open, inProgress, resolved, closed, changed: Int
  public var lastActivity: Int64
  public var covers: [Capture]
  public var id: String { version.id }
}

public struct ProjectSummary: Codable, Identifiable, Equatable, Sendable {
  public var project: Project
  public var versions: [VersionSummary]
  public var lastActivity: Int64
  public var id: String { project.id }
}

public struct ReddleError: Error, LocalizedError, CustomStringConvertible {
  public var message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
  public var description: String { message }
}

public func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

public func slugify(_ s: String) -> String {
  let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
  var out = ""
  for ch in folded.unicodeScalars {
    if CharacterSet.alphanumerics.contains(ch), ch.isASCII { out.unicodeScalars.append(ch) } else if !out.hasSuffix("-") { out += "-" }
  }
  return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
}
