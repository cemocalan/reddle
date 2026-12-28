import Foundation
import ReddleCore

/// `--flag value`, `--flag=value`, `-m value` and switches. Everything else is positional.
struct Args {
  var positional: [String] = []
  var options: [String: [String]] = [:]
  var switches: Set<String> = []

  static let short = ["-p": "project", "-v": "version", "-m": "message", "-f": "flow", "-h": "help"]
  static let isSwitch: Set<String> = [
    "json", "help", "all", "changed", "write", "yes", "forever", "force", "chain", "screens", "archived", "dry-run", "claude", "codex", "gemini", "claim", "pending", "join", "local",
  ]

  init(_ raw: [String]) throws {
    var it = raw.makeIterator()
    while let a = it.next() {
      if a == "--" { while let r = it.next() { positional.append(r) }; break }
      var name: String?
      var value: String?
      if a.hasPrefix("--") {
        let body = a.dropFirst(2)
        if let eq = body.firstIndex(of: "=") { (name, value) = (String(body[..<eq]), String(body[body.index(after: eq)...])) } else { name = String(body) }
      } else if let s = Args.short[a] { name = s }
      guard let name else { positional.append(a); continue }
      if Args.isSwitch.contains(name), value == nil { switches.insert(name); continue }
      guard let v = value ?? it.next() else { throw ReddleError("--\(name) needs a value") }
      options[name, default: []].append(v)
    }
  }

  func has(_ s: String) -> Bool { switches.contains(s) }
  subscript(_ name: String) -> String? { options[name]?.last }
  func list(_ name: String) -> [String] {
    (options[name] ?? []).flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }.filter { !$0.isEmpty }
  }
  /// Rejects typos, so an agent finds out instead of getting a silent no-op.
  func allow(_ names: String...) throws {
    let ok = Set(names).union(["json", "help", "as"])
    if let bad = Set(options.keys).union(switches).subtracting(ok).sorted().first {
      throw ReddleError("This command does not take --\(bad)." + (names.isEmpty ? "" : " It takes: " + names.map { "--\($0)" }.joined(separator: ", ")))
    }
  }
}
