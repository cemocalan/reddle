import CryptoKit
import Darwin
import Foundation
import ReddleCore

func skill(_ a: Args) throws {
  try a.allow("claude", "codex", "gemini")
  guard a.positional.count > 1 else {
    return print(try String(contentsOf: skillSource().appendingPathComponent("SKILL.md"), encoding: .utf8))
  }
  let action = a.positional[1]
  guard a.positional.count == 2, ["install", "uninstall"].contains(action),
    ["claude", "codex", "gemini"].allSatisfy({ a[$0] == nil })
  else { throw ReddleError("Usage: reddle skill [install | uninstall] [--claude] [--codex] [--gemini]") }

  let source = action == "install" ? try Data(contentsOf: skillSource().appendingPathComponent("SKILL.md")) : nil
  let home = env["HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil } ?? FileManager.default.homeDirectoryForCurrentUser
  let all = !a.has("claude") && !a.has("codex") && !a.has("gemini")
  var dirs: [String] = []
  if all || a.has("claude") { dirs.append(".claude/skills") }
  if all || a.has("codex") { dirs.append(".codex/skills") }
  if all || a.has("gemini") { dirs += [".gemini/config/skills", ".gemini/skills"] }
  for dir in dirs {
    try updateSkill(home.appendingPathComponent(dir).appendingPathComponent("reddle"), source: source)
  }
}

/// Only replace a file that still matches our last install. Never remove a skill directory recursively.
private func updateSkill(_ dir: URL, source: Data?) throws {
  let fm = FileManager.default
  let file = dir.appendingPathComponent("SKILL.md"), receipt = dir.appendingPathComponent(".reddle-sha256")
  func kind(_ url: URL) -> FileAttributeType? {
    (try? fm.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType
  }
  func digest(_ data: Data) -> Data {
    Data(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().utf8)
  }

  if let type = kind(dir) {
    guard type == .typeDirectory, kind(file) == .typeRegular, kind(receipt) == .typeRegular,
      let installed = try? Data(contentsOf: file), let saved = try? Data(contentsOf: receipt), saved == digest(installed)
    else {
      err("Kept \(dir.path) because it is customised or was installed separately.")
      return
    }
    if let source {
      if installed == source { return print("Already installed \(dir.path)") }
      try source.write(to: file, options: .atomic)
      try digest(source).write(to: receipt, options: .atomic)
    } else {
      guard unlink(file.path) == 0, unlink(receipt.path) == 0 else { throw ReddleError("Could not remove the skill in \(dir.path)") }
      _ = rmdir(dir.path)  // Leaves any other files in place.
      return print("Removed \(file.path)")
    }
  } else {
    guard let source else { return }
    try fm.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    try source.write(to: file, options: .withoutOverwriting)
    try digest(source).write(to: receipt, options: .withoutOverwriting)
  }
  print("Installed \(dir.path)")
}
