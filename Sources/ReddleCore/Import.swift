import Foundation

/// A whole review described in one JSON file. Importing it again updates what changed and leaves notes alone.
public struct Manifest: Codable {
  public struct LinkSpec: Codable {
    public var from: String?
    public var to: String
    public var label: String?
  }
  public struct ScreenSpec: Codable {
    public var key: String?
    public var title: String?
    public var kind: ScreenKind?
    public var state, description, device, source: String?
    public var tags: [String]?
    /// Path of an image or video, relative to the manifest.
    public var capture: String?
    /// Path of the earlier look, for a side by side comparison.
    public var before: String?
    public var elements: [Element]?
    public var x, y: Double?
    /// Screens this one leads to: a key, or an object with a label.
    public var links: [LinkTarget]?
  }
  public enum LinkTarget: Codable {
    case key(String), spec(LinkSpec)
    public init(from d: Decoder) throws {
      if let s = try? d.singleValueContainer().decode(String.self) { self = .key(s) } else { self = .spec(try LinkSpec(from: d)) }
    }
    public func encode(to e: Encoder) throws {
      switch self {
      case .key(let k): var c = e.singleValueContainer(); try c.encode(k)
      case .spec(let s): try s.encode(to: e)
      }
    }
  }
  public struct FlowSpec: Codable {
    public var key: String?
    public var name: String
    public var description: String?
    /// Links each screen to the next one.
    public var chain: Bool?
    public var screens: [ScreenSpec]?
  }
  public var project: String?
  public var version: String?
  public var projectDescription: String?
  public var versionDescription: String?
  public var flows: [FlowSpec]?
  /// Screens that belong to no flow.
  public var screens: [ScreenSpec]?
  public var links: [LinkSpec]?
}

public struct ImportResult: Codable {
  public var project = "", version = "", versionId = ""
  public var screensAdded = 0, screensUpdated = 0, capturesAdded = 0, capturesUnchanged = 0, links = 0
  public var screens: [String: String] = [:]
}

extension Store {
  public func importManifest(_ m: Manifest, base: URL, project: String? = nil, version: String? = nil, author: String, from place: Place? = nil, join: Bool = false) throws -> ImportResult {
    guard let pname = project ?? m.project else { throw ReddleError("The manifest has no \"project\". Add one or pass --project") }
    guard let vname = version ?? m.version else { throw ReddleError("The manifest has no \"version\". Add one or pass --version") }
    func resolve(_ p: String) -> URL {
      let path = (p as NSString).expandingTildeInPath
      return (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
    }

    // Check every file first, so a typo does not leave half an import behind.
    let all = (m.flows ?? []).flatMap { $0.screens ?? [] } + (m.screens ?? [])
    let missing = all.flatMap { [$0.before, $0.capture] }.compactMap { $0 }.filter { !FileManager.default.fileExists(atPath: resolve($0).path) }
    if !missing.isEmpty { throw ReddleError("These files do not exist:\n" + missing.map { "  \(resolve($0).path)" }.joined(separator: "\n")) }

    var out = ImportResult()
    return try db.transaction {
      let p = try ensureProject(pname, description: m.projectDescription)
      let v = try ensureVersion(p, vname, description: m.versionDescription, from: place, join: join)
      (out.project, out.version, out.versionId) = (p.name, v.name, v.id)
      var pending: [(from: String, to: String, label: String)] = []

      func add(_ s: Manifest.ScreenSpec, flow: Flow?) throws -> String {
        var spec = Store.ScreenSpec()
        (spec.key, spec.title, spec.kind, spec.state) = (s.key, s.title, s.kind, s.state)
        (spec.description, spec.device, spec.source, spec.tags) = (s.description, s.device, s.source, s.tags)
        (spec.x, spec.y, spec.flowId) = (s.x, s.y, flow?.id)
        let (scr, created) = try upsertScreen(v.id, spec)
        if created { out.screensAdded += 1 } else { out.screensUpdated += 1 }
        out.screens[scr.key] = scr.id
        // "before" only matters the first time; after that the stored captures are the history.
        if let b = s.before, try getScreen(scr.id)!.captures.isEmpty, try addCapture(scr.id, file: resolve(b), label: "before", author: author) != nil {
          out.capturesAdded += 1
        }
        if let c = s.capture {
          if try addCapture(scr.id, file: resolve(c), author: author, elements: s.elements) != nil { out.capturesAdded += 1 } else { out.capturesUnchanged += 1 }
        }
        for l in s.links ?? [] {
          switch l {
          case .key(let k): pending.append((scr.key, k, ""))
          case .spec(let q): pending.append((scr.key, q.to, q.label ?? ""))
          }
        }
        return scr.key
      }

      for f in m.flows ?? [] {
        let flow = try ensureFlow(v.id, f.name, key: f.key, description: f.description)
        var last: String?
        for s in f.screens ?? [] {
          let key = try add(s, flow: flow)
          if f.chain == true, let last { pending.append((last, key, "")) }
          last = key
        }
      }
      for s in m.screens ?? [] { _ = try add(s, flow: nil) }
      for l in m.links ?? [] {
        guard let from = l.from else { throw ReddleError("A link in \"links\" needs a \"from\"") }
        pending.append((from, l.to, l.label ?? ""))
      }
      for l in pending {
        guard let a = try findScreen(v.id, l.from) else { throw ReddleError("A link starts at \"\(l.from)\", which is not a screen in this version") }
        guard let b = try findScreen(v.id, l.to) else { throw ReddleError("A link points to \"\(l.to)\", which is not a screen in this version") }
        try addLink(v.id, from: a.id, to: b.id, label: l.label)
        out.links += 1
      }
      return out
    }
  }
}
