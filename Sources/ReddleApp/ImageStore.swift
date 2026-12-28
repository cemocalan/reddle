import AppKit
import ReddleCore

/// Decodes captures off the main thread and keeps recent ones in memory.
@MainActor final class ImageStore {
  enum Level { case thumb, full }
  private let thumbs = NSCache<NSString, CGImage>()
  private let fulls = NSCache<NSString, CGImage>()
  private var loading: Set<String> = []
  private(set) var failed: Set<String> = []
  var onLoad: () -> Void = {}
  private var tries: [String: Int] = [:]
  private let stills = OperationQueue()
  /// Frames come from a system service that can stall on a busy Mac. On their own queue they never hold up a screenshot.
  private let frames = OperationQueue()

  init() {
    for (q, n) in [(stills, 4), (frames, 2)] {
      q.maxConcurrentOperationCount = n
      q.qualityOfService = .userInitiated
    }
    thumbs.totalCostLimit = 250 << 20
    fulls.totalCostLimit = 350 << 20
  }

  /// The best image already in memory. Starts loading the wanted one when it is missing.
  func image(_ c: Capture, _ level: Level) -> CGImage? {
    let level = c.kind == .video ? .full : level  // one frame does for both
    let key = c.sha as NSString
    let full = fulls.object(forKey: key), thumb = thumbs.object(forKey: key)
    let hit = level == .full ? full : thumb ?? full
    if hit == nil { load(c, level) }
    return hit ?? thumb
  }

  private func load(_ c: Capture, _ level: Level) {
    let tag = "\(c.sha)\(level == .full ? "f" : "t")"
    guard !failed.contains(c.sha), loading.insert(tag).inserted else { return }
    let url = URL(fileURLWithPath: c.file), sha = c.sha, video = c.kind == .video
    // Long pages only show their top on the map, so they need more pixels for the same width.
    let px = video ? 1600 : level == .full ? nil : MapLayout.isLong(c) ? min(4000, 480 * c.height / max(1, c.width)) : 800
    let op = BlockOperation { [weak self] in
      #if DEBUG
        // Lets the tests see what happens on a busy Mac.
        if let s = ProcessInfo.processInfo.environment[video ? "REDDLE_SLOW_VIDEO" : "REDDLE_SLOW_IMAGE"].flatMap(Double.init) { Thread.sleep(forTimeInterval: s) }
      #endif
      let img = video ? Media.frame(url, at: 0, maxPixel: px) : Media.image(url, maxPixel: px)
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self else { return }
          self.loading.remove(tag)
          if let img {
            (level == .full ? self.fulls : self.thumbs).setObject(img, forKey: sha as NSString, cost: img.bytesPerRow * img.height)
          } else {
            self.tries[sha, default: 0] += 1
            if self.tries[sha]! < 3 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self.load(c, level) } }; return }
            self.failed.insert(sha)
          }
          self.onLoad()
        }
      }
    }
    op.queuePriority = level == .full ? .high : .normal
    (video ? frames : stills).addOperation(op)
  }
}
