import ReddleLink
import ReddleCore
import UIKit

/// Decodes captures off the main thread and keeps recent ones in memory. Fetches what is not on this phone yet.
@MainActor final class ImageStore {
  enum Level { case small, full }
  enum State: Equatable { case ready, loading, missing, failed }
  private let files: Files
  private let smalls = NSCache<NSString, CGImage>()
  private let fulls = NSCache<NSString, CGImage>()
  private var loading: [String: Date] = [:]
  private var tries: [String: Int] = [:]
  private var missing: Set<String> = []
  /// Specific relative file keys (`ab/1234.png`, `ab/1234-480.jpg`) removed from this iPhone; don't silently re-fetch until asked.
  private var withheldKeys: Set<String> = []
  private var generation = 0
  var onLoad: () -> Void = {}

  init(files: Files) {
    self.files = files
    smalls.totalCostLimit = 120 << 20
    fulls.totalCostLimit = 260 << 20
  }

  private func key(_ c: Capture, _ l: Level) -> String { "\(c.sha)\(l == .full ? "f" : "s")" }

  func isWithheld(_ c: Capture, width: Int? = nil) -> Bool {
    withheldKeys.contains(Files.key(c.media, width)) && files.local(c, width: width) == nil
  }

  func isMissingOrWithheld(_ c: Capture) -> Bool {
    c.kind == .video
      ? (isWithheld(c, width: Files.small) && isWithheld(c, width: nil)) || isWithheld(c, width: Files.small)
      : isWithheld(c, width: nil)
  }

  /// The best image in memory. Starts loading the wanted one when it is missing. A video only has a still, its moving picture comes from a player.
  func image(_ c: Capture, _ level: Level) -> CGImage? {
    let level = c.kind == .video ? .small : level, sha = c.sha as NSString
    let mainWidth: Int? = level == .small ? Files.small : nil
    let holdMain = isWithheld(c, width: mainWidth)
    let holdSmall = isWithheld(c, width: Files.small)
    let hit = level == .full
      ? (holdMain ? nil : fulls.object(forKey: sha))
      : (holdSmall ? nil : smalls.object(forKey: sha)) ?? (isWithheld(c, width: nil) ? nil : fulls.object(forKey: sha))
    if hit == nil, !holdMain { load(c, level) }
    if hit == nil, level == .full, smalls.object(forKey: sha) == nil, !holdSmall { load(c, .small) }  // quicker, so there is something to see
    return hit ?? (holdSmall ? nil : smalls.object(forKey: sha))
  }

  func state(_ c: Capture) -> State {
    let mainWidth: Int? = c.kind == .video ? Files.small : nil
    if isWithheld(c, width: mainWidth) { return .missing }
    let k = key(c, c.kind == .video ? .small : .full)
    if fulls.object(forKey: c.sha as NSString) != nil || c.kind == .video && smalls.object(forKey: c.sha as NSString) != nil { return .ready }
    if tries[k, default: 0] >= 3 { return .failed }
    return missing.contains(k) ? .missing : .loading
  }
  /// Seconds the reviewer has been waiting for it.
  func waited(_ c: Capture) -> Double { loading[key(c, c.kind == .video ? .small : .full)].map { Date().timeIntervalSince($0) } ?? 0 }

  /// The longest side to decode. More than 12000 does not fit a texture, and the capture on show has to stay in memory together with the one on either side of it.
  private static func longest(_ c: Capture) -> Int {
    let w = Double(max(1, c.width)), h = Double(max(1, c.height)), room = 20_000_000.0
    return Int(min(12000, max(w, h) * min(1, (room / (w * h)).squareRoot())))
  }

  private func load(_ c: Capture, _ level: Level) {
    let k = key(c, level)
    let width: Int? = level == .small ? Files.small : nil
    guard loading[k] == nil, tries[k, default: 0] < 3, !missing.contains(k), !isWithheld(c, width: width) else { return }
    let gen = generation
    loading[k] = Date()
    Task {
      defer { loading[k] = nil; onLoad() }
      do {
        let u = try await files.get(c, width: width)
        let most = ImageStore.longest(c)
        guard let img = await Task.detached(priority: .userInitiated, operation: { Media.image(u, maxPixel: most) }).value else { throw URLError(.cannotDecodeContentData) }
        guard generation == gen, !isWithheld(c, width: width) else { return }
        (level == .full ? fulls : smalls).setObject(img, forKey: c.sha as NSString, cost: img.bytesPerRow * img.height)
        tries[k] = nil
      } catch is CancellationError {
      } catch let e as Away where e.kind != .wrong { missing.insert(k) } catch let e as URLError where e.code != .cannotDecodeContentData && e.code != .cannotDecodeRawData { missing.insert(k) } catch {
        tries[k, default: 0] += 1
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }
  /// The Mac is back, or the reviewer asked for it.
  func tryAgain() {
    missing = []
    tries = [:]
    onLoad()
  }
  /// Clears decoded images and keeps removed file variants from immediately re-downloading.
  func withhold(keys: Set<String>) {
    guard !keys.isEmpty else { return }
    generation += 1
    withheldKeys.formUnion(keys)
    fulls.removeAllObjects()
    smalls.removeAllObjects()
    missing = []
    tries = [:]
    onLoad()
  }
  func allow(keys: Set<String>) {
    withheldKeys.subtract(keys)
    missing = []
    tries = [:]
    onLoad()
  }
  func allowAll() {
    guard !withheldKeys.isEmpty else { return }
    withheldKeys = []
    missing = []
    tries = [:]
    onLoad()
  }
  func forgetDecoded() { fulls.removeAllObjects() }
}
