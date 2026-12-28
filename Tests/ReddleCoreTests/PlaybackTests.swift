import Foundation
import Testing

@testable import ReddleCore

private let clip = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("e2e/coin.mp4").path

@Test @MainActor func aVideoGoesOnWhereItWasLeft() {
  func capture(_ id: String, _ kind: CaptureKind = .video) -> Capture {
    Capture(id: id, screenId: "s1", kind: kind, file: clip, label: "", width: 100, height: 100, duration: kind == .video ? 3 : nil, sha: id, elements: [], sort: 0, author: "", createdAt: 0)
  }
  let p = Playback(), old = capture("c1"), new = capture("c2"), other = capture("c3"), still = capture("c4", .image)
  p.load([new])
  p.seek(1.2)
  // Straight to comparing and back is still about the same moment.
  p.load([old, new])
  #expect(p.time == 1.2)
  p.seek(2.4)
  p.load([new])
  #expect(p.time == 2.4)
  // Looking at a fix does not count, whether it comes right after or from another screen. The iPhone clears first, as files can take a while.
  p.load([old, new], passing: true)
  p.seek(0.6)
  p.load([new])
  #expect(p.time == 2.4)
  for between in [still, other] {
    p.load([between])
    p.clear()
    p.load([old, new], passing: true)
    p.seek(0.6)
    p.clear()
    p.load([between])
    p.clear()
    p.load([new])
    #expect(p.time == 2.4)
  }
  // With something else in between, each has its own place.
  p.load([still])
  p.load([old, new])
  p.seek(0.9)
  p.load([still])
  p.load([new])
  #expect(p.time == 2.4)
}
