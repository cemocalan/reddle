import ReddleCore
import SwiftUI

/// Words and symbols that show up in more than one place.
enum Say {
  static func count(_ n: Int, _ thing: String) -> String { "\(n) \(thing)\(n == 1 ? "" : thing.hasSuffix("x") ? "es" : "s")" }
  static func size(_ bytes: Int64) -> String { bytes <= 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
  /// "Today at 13:41", or the date.
  static func when(_ ms: Int64) -> String { days.string(from: Date(timeIntervalSince1970: Double(ms) / 1000)) }
  private static let days: DateFormatter = {
    let f = DateFormatter()
    (f.dateStyle, f.timeStyle, f.doesRelativeDateFormatting) = (.medium, .short, true)
    return f
  }()
}

extension Verdict {
  var title: String { switch self { case .unreviewed: "Not reviewed"; case .good: "Looks good"; case .needsWork: "Needs work" } }
  var symbol: String { switch self { case .unreviewed: "circle.dashed"; case .good: "checkmark.circle.fill"; case .needsWork: "exclamationmark.circle.fill" } }
  @MainActor var colour: Color { switch self { case .unreviewed: Tokens.subtle.color; case .good: Tokens.good.color; case .needsWork: Tokens.accent.color } }
}
extension NoteStatus {
  var title: String { switch self { case .open: "Open"; case .inProgress: "In progress"; case .resolved: "Resolved"; case .closed: "Closed" } }
  var symbol: String { switch self { case .open: "circle"; case .inProgress: "clock"; case .resolved: "checkmark.circle"; case .closed: "checkmark.circle.fill" } }
  @MainActor var colour: Color { switch self { case .open, .inProgress: Tokens.subtle.color; case .resolved: Tokens.pending.color; case .closed: Tokens.good.color } }
}
extension Standing {
  @MainActor var colour: Color { switch self { case .unreviewed: Tokens.line.color; case .good: Tokens.good.color; case .needsWork: Tokens.accent.color; case .fix: Tokens.pending.color } }
}
extension Workspace {
  /// The way a note's target reads in a list.
  func heading(of n: Note) -> String {
    switch n.target {
    case .flow: "Flow \u{00B7} \(target(of: n))"
    case .version: "Version \u{00B7} \(version.name)"
    case .link: links.first { $0.id == n.linkId }.map(ends) ?? "Link"
    case .screen: target(of: n)
    }
  }
  /// The two screens a link joins. Its label says little, as every decision has a "no".
  func ends(of l: ScreenLink) -> String { "\(screen(l.fromId)?.fullTitle ?? "Screen") \u{2192} \(screen(l.toId)?.fullTitle ?? "Screen")" }
  /// What a second line can add: the label of a link, or the part of a video.
  func detail(of n: Note) -> String? {
    guard n.target == .link else { return scope(of: n) }
    let l = links.first { $0.id == n.linkId }?.label ?? ""
    return l.isEmpty ? "Link" : "Link \u{00B7} \(l)"
  }
}
