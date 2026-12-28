import Foundation

/// What the Mac and the phone say to each other.
public enum Remote {
  /// Goes up when an older phone or Mac would misunderstand.
  public static let version = 1
  /// The phone sends its version in this header with everything. A web page cannot, so it can never reach the data.
  public static let header = "Reddle-Phone"
  /// Which Reddle the phone means. Another one can turn up at the same address, and its notes have the same numbers.
  public static let library = "Reddle-Library"
  /// The narrowest and widest small copies the Mac makes.
  public static let widths = 64...2000

  /// Ids become names of files on the phone, so nothing that could lead to another folder may be in them.
  public static func plain(_ id: String) -> Bool { (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 } }
  /// Whether this names a capture: "ab/", 24 hex digits and an ending.
  public static func isMedia(_ name: String) -> Bool { name.wholeMatch(of: #/[0-9a-f]{2}/[0-9a-f]{24}\.[A-Za-z0-9]{1,8}/#) != nil }

  public struct Hello: Codable, Equatable, Sendable {
    /// Stays with the data, also when the address changes.
    public var id: String
    /// The name of the Mac.
    public var name: String
    public var version: Int
    public init(id: String, name: String, version: Int = Remote.version) { (self.id, self.name, self.version) = (id, name, version) }
  }

  public struct Changes: Codable, Sendable {
    public var changes: [Change]
    /// The version on show, to get it back as it is afterwards.
    public var showing: String?
    public init(_ changes: [Change], showing: String?) { (self.changes, self.showing) = (changes, showing) }
  }
  public struct Changed: Codable, Sendable {
    public var outcomes: [Change.Outcome]
    public var workspace: Workspace?
    public init(_ outcomes: [Change.Outcome], workspace: Workspace?) { (self.outcomes, self.workspace) = (outcomes, workspace) }
  }

  public struct HandOff: Codable, Sendable {
    public var versionId: String
    public var noteIds: [String]
    public var scope: String
    public init(versionId: String, noteIds: [String], scope: String) { (self.versionId, self.noteIds, self.scope) = (versionId, noteIds, scope) }
  }
  /// The words for an agent. They only count as handed off once the phone says that they went somewhere.
  public struct Prompt: Codable, Sendable {
    public var prompt: String
    public var handoff: String
    public var notes: [String]
    public var at: Int64
    public init(prompt: String, handoff: String, notes: [String], at: Int64) { (self.prompt, self.handoff, self.notes, self.at) = (prompt, handoff, notes, at) }
  }
  public struct Problem: Codable, Sendable {
    public var error: String
    public init(error: String) { self.error = error }
  }
}

extension Capture {
  /// The file's name in the media folder, such as "3f/3fa9….png". On the phone `file` is this name already.
  public var media: String { file.split(separator: "/").suffix(2).joined(separator: "/") }
}

extension Workspace {
  /// Without what only means something on the Mac.
  public var forPhone: Workspace {
    var w = self
    for i in w.screens.indices { w.screens[i].captures = w.screens[i].captures.map(\.forPhone) }
    w.lastHandoff?.dir = ""
    return w
  }
}
extension VersionSummary {
  public var forPhone: VersionSummary {
    var v = self
    v.covers = v.covers.map(\.forPhone)
    return v
  }
}
extension ProjectSummary {
  public var forPhone: ProjectSummary {
    var p = self
    p.versions = p.versions.map(\.forPhone)
    return p
  }
}
extension Capture {
  var forPhone: Capture {
    var c = self
    if c.bytes == nil, FileManager.default.fileExists(atPath: file) {
      c.bytes = (try? URL(fileURLWithPath: file).resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }
    (c.file, c.elements) = (media, [])
    return c
  }
}
