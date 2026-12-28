import Foundation

/// Where an agent was working when it added to a version: a git worktree, or just a folder when there is no git.
public struct Place: Codable, Equatable, Sendable {
  /// The top of the worktree, or the folder the agent was in.
  public var folder: String
  /// The git data all worktrees of one clone share. Empty without git.
  public var repo = ""
  /// Empty without git, and when no branch is checked out.
  public var branch = ""
  /// Short commit, only when no branch is checked out.
  public var commit = ""

  public var isGit: Bool { !repo.isEmpty }
  var folderName: String { (folder as NSString).lastPathComponent }
  /// The branch, else the commit, else the folder. Agents read this and the line below, so both are cleaned.
  public var name: String { Store.plain(!branch.isEmpty ? branch : !commit.isEmpty ? commit : folderName) }
  public var described: String {
    let at = Store.plain(folder, limit: 600)
    return branch.isEmpty && commit.isEmpty ? at : "\(branch.isEmpty ? "commit" : "branch") \(name) in \(at)"
  }

  public enum Match { case same, otherBranch, unsure, different }

  /// Two worktrees are the same line of work when they have the same branch, which happens when one replaces the other.
  /// Without git there is no telling, so it never says "different".
  public func match(_ o: Place) -> Match {
    if folder == o.folder { return branch == o.branch || !isGit || !o.isGit ? .same : .otherBranch }
    if isGit, o.isGit { return repo == o.repo && !branch.isEmpty && branch == o.branch ? .same : .different }
    return folder.hasPrefix(o.folder + "/") || o.folder.hasPrefix(folder + "/") ? .same : .unsure
  }

  /// Reads git's own files, so it needs no git command. Nil when the folder says nothing about the project, such as the home or a temporary folder.
  public static func current(
    at path: String = FileManager.default.currentDirectoryPath, home: String = NSHomeDirectory(), temporary: [String] = ["/tmp", "/var/folders", NSTemporaryDirectory()]
  ) -> Place? {
    let start = real(path), home = real(home)
    var dir = URL(fileURLWithPath: start), submodule: Place?
    while dir.path != "/", dir.path != home {
      if let (p, isSubmodule) = git(dir) {
        if !isSubmodule { return p }
        submodule = submodule ?? p  // the project around it counts, if there is one
      }
      dir.deleteLastPathComponent()
    }
    if let submodule { return submodule }
    if start == "/" || start == home || temporary.map(real).contains(where: { start == $0 || start.hasPrefix($0 + "/") }) { return nil }
    return Place(folder: start)
  }

  private static func real(_ p: String) -> String {
    guard let r = realpath(p, nil) else { return URL(fileURLWithPath: p).standardizedFileURL.path }
    defer { free(r) }
    return String(cString: r)
  }
  private static func read(_ u: URL) -> String? {
    (try? String(contentsOf: u, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func git(_ dir: URL) -> (Place, submodule: Bool)? {
    let dot = dir.appendingPathComponent(".git")
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: dot.path, isDirectory: &isDir) else { return nil }
    func path(_ s: String, from base: URL) -> URL { URL(fileURLWithPath: real(s.hasPrefix("/") ? s : base.appendingPathComponent(s).path)) }
    var data = dot, submodule = false
    if !isDir.boolValue {
      guard let line = read(dot), line.hasPrefix("gitdir:") else { return nil }
      data = path(line.dropFirst(7).trimmingCharacters(in: .whitespaces), from: dir)
    }
    guard let head = read(data.appendingPathComponent("HEAD")) else { return nil }
    var shared = data
    // A linked worktree points to the data it shares. A submodule has none of that.
    if let c = read(data.appendingPathComponent("commondir")) { shared = path(c, from: data) } else { submodule = !isDir.boolValue }

    var p = Place(folder: real(dir.path), repo: real(shared.path))
    let prefix = "ref: refs/heads/"
    /// Only what git itself allows as a name. ".invalid" is what newer repositories put here, as they keep the name elsewhere.
    func branch(_ s: Substring) -> String {
      let bad = s == ".invalid" || s.count > 250 || s.unicodeScalars.contains { $0.properties.isWhitespace || Store.isHidden($0) || "~^:?*[\\".unicodeScalars.contains($0) }
      return bad ? "" : String(s)
    }
    if head.hasPrefix(prefix) { p.branch = branch(head.dropFirst(prefix.count)) }
    if !head.hasPrefix("ref:") {
      // Git lets go of the branch during a rebase, and notes which one it was.
      for f in ["rebase-merge/head-name", "rebase-apply/head-name"] {
        if let b = read(data.appendingPathComponent(f)), b.hasPrefix("refs/heads/") { p.branch = branch(b.dropFirst(11)) }
      }
      if p.branch.isEmpty, head.allSatisfy(\.isHexDigit) { p.commit = String(head.prefix(7)) }
    }
    return (p, submodule)
  }
}

extension Version {
  /// Where the latest screens came from.
  public var place: Place? { places.last }

  /// What to show next to the version name, and nil when that would say nothing new.
  /// `among` is every version of the project. A short label drops the part of a branch name that all of them could do without.
  public func placeLabel(among: [Version], full: Bool = false) -> String? {
    guard let p = place else { return nil }
    /// The fewest last parts of a path that tell it apart from the others.
    func short(_ s: String, _ others: [String]) -> String {
      let parts = s.split(separator: "/").map(String.init)
      for n in 1...max(1, parts.count) {
        let end = parts.suffix(n)
        if !others.contains(where: { $0 != s && Array($0.split(separator: "/").map(String.init).suffix(n)) == Array(end) }) { return end.joined(separator: "/") }
      }
      return s
    }
    let label: String, whole: String
    if !p.branch.isEmpty {
      (label, whole) = (short(p.branch, among.compactMap(\.place?.branch)), p.branch)
    } else if !p.commit.isEmpty {
      (label, whole) = (p.commit, p.commit)
    } else {
      let folders = Set(among.compactMap(\.place?.folder))
      if folders.count < 2 { return nil }
      label = short(p.folder, Array(folders))
      whole = label
    }
    // "2.5 dark-mode" already says feature/dark-mode.
    func says(_ word: String) -> Bool {
      func inWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "-" || c == "_" }
      var from = name.startIndex
      while let r = name.range(of: word, options: .caseInsensitive, range: from..<name.endIndex) {
        if r.lowerBound == name.startIndex || !inWord(name[name.index(before: r.lowerBound)]), r.upperBound == name.endIndex || !inWord(name[r.upperBound]) { return true }
        from = r.upperBound
      }
      return false
    }
    return says(whole) || says(label) ? nil : Store.plain(full ? whole : label)
  }

  /// How a place relates to all the places this version was worked on from. Nil when either is unknown.
  public func match(_ here: Place?) -> Place.Match {
    guard let here, !places.isEmpty else { return .unsure }
    let all = places.map { $0.match(here) }
    return [.same, .otherBranch, .unsure].first(where: all.contains) ?? .different
  }
}

extension Store {
  /// Checks that work from `place` belongs in this version, and remembers it. Screens from another worktree would pose as fixes.
  /// Returns something the agent should know, if anything.
  @discardableResult
  public func enter(_ versionId: String, from place: Place?, join: Bool = false) throws -> String? {
    guard let place, let v = try getVersion(versionId) else { return nil }
    var places = v.places, notice: String?
    if let i = places.lastIndex(where: { [.same, .otherBranch].contains($0.match(place)) }) {
      if places[i].isGit, !place.isGit { return nil }  // knows less than what is stored
      if places[i].match(place) == .otherBranch {
        notice = "\(Store.plain(v.name)) had screens from branch \(places[i].name) and now gets some from \(place.name). If that is separate work, give it its own version: \(try ownName(v, place))"
      }
      if i == places.count - 1, places[i] == place { return nil }
      places.remove(at: i)
    } else if places.contains(where: { $0.isGit }), !place.isGit {
      return nil
    } else if !join, v.match(place) == .different {
      let project = try getProject(v.projectId)?.name ?? ""
      throw ReddleError(
        """
        \(Store.plain(project)) \(Store.plain(v.name)) came from \(v.place!.described).
        You are on \(place.described), so your screens would pose as changes to that work. Nothing was added.
        To keep them apart, use your own version: \(try ownName(v, place))
        If you are carrying on the same work, run this again with --join.
        """)
    } else if !join, let last = places.last, !last.isGit, !place.isGit {
      notice = "\(Store.plain(v.name)) also has screens from \(last.described). If that is a separate copy of the project, give this one its own version."
    }
    var new = place
    if let old = v.places.last(where: { $0.match(place) == .same }), !old.isGit, !place.isGit, old.folder.count < place.folder.count { new = old }  // a subfolder of the same project
    if new == v.place { return notice }
    places.append(new)
    try db.run("UPDATE version SET places = ? WHERE id = ?", [Store.text(Array(places.suffix(12))), num(v.id, "version")])
    return notice
  }

  /// A free version name for work done somewhere else, as an option to paste: -v "2.5 dark-mode"
  func ownName(_ v: Version, _ place: Place) throws -> String {
    func tail(_ p: Place) -> String { (p.name as NSString).lastPathComponent }
    // Two clones on the same branch differ by folder.
    let own = v.places.contains { tail($0) == tail(place) } ? place.folderName : tail(place)
    var base = v.name
    for p in v.places where base.hasSuffix(" " + tail(p)) { base = String(base.dropLast(tail(p).count + 1)) }
    // An agent pastes this into a shell, and a branch may be called "x;$(y)". Only characters that mean nothing there.
    let safe = "\(base) \(own)".scalars { $0.properties.isAlphabetic || $0.properties.generalCategory == .decimalNumber || " ._-+/(),".unicodeScalars.contains($0) }.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    let name = safe.isEmpty ? "mine" : safe
    var out = name, n = 2
    let project = Project(id: v.projectId, slug: "", name: "", description: "", sort: 0, createdAt: 0, updatedAt: 0)
    while let taken = try findVersion(project, out), taken.match(place) == .different || taken.id == v.id { (out, n) = ("\(name) \(n)", n + 1) }
    return "-v \"\(out)\""
  }
}
