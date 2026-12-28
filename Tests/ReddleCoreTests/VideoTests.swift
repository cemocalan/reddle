import AVFoundation
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import ReddleCore

extension Box {
  /// A grey clip that gets lighter with every frame.
  func clip(_ name: String, seconds: Double, w: Int = 320, h: Int = 180) async throws -> URL {
    let url = dir.appendingPathComponent(name), out = try AVAssetWriter(url: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
    let feed = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    out.add(input)
    out.startWriting()
    out.startSession(atSourceTime: .zero)
    let n = Int(seconds * 30)
    for i in 0..<n {
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
      var b: CVPixelBuffer?
      CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &b)
      CVPixelBufferLockBaseAddress(b!, [])
      memset(CVPixelBufferGetBaseAddress(b!)!, Int32(20 + 200 * i / n), CVPixelBufferGetDataSize(b!))
      CVPixelBufferUnlockBaseAddress(b!, [])
      feed.append(b!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
    }
    input.markAsFinished()
    await out.finishWriting()
    return url
  }
}

@Test func agentsSeeTheMomentTheStretchOrTheWholeVideo() async throws {
  let b = try Box(), (v, s) = try b.screen("Coin")
  let c = try b.store.addCapture(s.id, file: try await b.clip("coin.mp4", seconds: 2))!
  func add(_ body: String, _ time: Double?, _ until: Double? = nil, marks: [Mark] = []) throws -> Note {
    try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, captureId: c.id, body: body, marks: marks, time: time, until: until)
  }
  let moment = try add("Here", 1, marks: [.point(Pt(0.5, 0.5))]), stretch = try add("Jerky", 0.5, 0.9), whole = try add("Too slow", nil), drawn = try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, captureId: c.id, body: "Mid", marks: [.point(Pt(0.2, 0.2))], time: 0.5, until: 1, markedAt: 0.8), backwards = try add("One frame", 1.5, 1.2)
  #expect(stretch.until == 0.9 && backwards.until == nil)
  let r = try b.store.createHandoff(versionId: v.id, noteIds: [moment, stretch, whole, drawn, backwards].map(\.id), scope: "open")
  for t in ["- At 0:01.00 in the video", "- From 0:00.50 to 0:00.90 in the video", "- About the whole video, 0:02.00 long", "- The frame at 0:00.50: ", "- Marked image: ", "- Marked image, the frame at 0:00.80: "] { #expect(r.markdown.contains(t), "\(t)") }
  let images = r.reviewFile.deletingLastPathComponent().appendingPathComponent("images").path, files = try FileManager.default.contentsOfDirectory(atPath: images)
  for n in [moment, stretch, whole] { #expect(files.contains("\(n.id)-frames.png")) }
  #expect(!files.contains("\(whole.id).png"))  // one frame would not say which
  #expect(r.json.contains("\"until\" : 0.9"))

  try b.store.setNote(stretch.id, span: .some(nil))
  #expect(try b.store.getNote(stretch.id)!.time == nil && b.store.getNote(stretch.id)!.until == nil)
  try b.store.setNote(stretch.id, span: Store.Span(0.2, 0.4))
  #expect(try b.store.getNote(stretch.id)!.until == 0.4)
}

@Test func timesNeverRoundUpToSixtySeconds() {
  let running = { Store.timecode($0, places: 1) }
  #expect(running(59.99) == "0:59.9" && running(60) == "1:00.0" && running(1.3) == "0:01.3" && running(3723.45) == "1:02:03.4")
  #expect(Store.timecode(1.3) == "0:01.30" && Store.timecode(0.6) == "0:00.60" && Store.timecode(1.0999) == "0:01.10" && Store.timecode(59.996) == "1:00.00")
  #expect(Store.timecodes([0.3, 0.3042]) == ["0:00.300", "0:00.304"] && Store.timecodes([1.1, 1.5]) == ["0:01.10", "0:01.50"] && Store.timecodes([1, 1]) == ["0:01.00", "0:01.00"])
}

@Test func aMovingGifIsNotTakenForAStill() throws {
  let b = try Box(), (_, s) = try b.screen("Spinner"), gif = b.dir.appendingPathComponent("a.gif")
  let still = Media.image(try b.png("a.png"))!, out = CGImageDestinationCreateWithURL(gif as CFURL, UTType.gif.identifier as CFString, 2, nil)!
  for _ in 0..<2 { CGImageDestinationAddImage(out, still, nil) }
  #expect(CGImageDestinationFinalize(out))
  let error = #expect(throws: ReddleError.self) { try b.store.addCapture(s.id, file: gif) }
  #expect(error!.message.contains("add it as a video") && error!.message.contains("ffmpeg -i in.gif"))
}

@Test func clearingNotesCanBePutBack() throws {
  let b = try Box(), (v, one) = try b.screen("One"), (_, two) = try b.screen("Two", version: v), (_, three) = try b.screen("Three", version: v)
  let next = try b.store.ensureVersion(b.store.ensureProject("App"), "2.0"), (_, far) = try b.screen("Far", version: next)
  func add(_ s: Screen, _ v: Version) throws -> Note { try b.store.addNote(versionId: v.id, target: .screen, screenId: s.id, body: "x") }
  let a = try add(one, v), a2 = try add(one, v), c = try add(two, v), d = try add(far, next), general = try b.store.addNote(versionId: v.id, target: .version, body: "All")
  try b.store.setVerdict(one.id, .needsWork); try b.store.setVerdict(two.id, .good); try b.store.setVerdict(three.id, .needsWork)
  func left(_ v: Version) throws -> Set<String> { Set(try b.store.workspace(v.id).notes.map(\.id)) }
  func verdicts() throws -> [Verdict] { try [one, two, three].map { try b.store.getScreen($0.id)!.verdict } }

  let agents = try b.store.addNote(versionId: v.id, target: .screen, screenId: two.id, body: "From an agent", author: "Codex")
  let page = try b.store.clearNotes(b.store.reviewerNotes(screen: one.id, versions: [v.id]).map(\.id))
  #expect(try Set(page.notes) == [a.id, a2.id] && left(v) == [c.id, general.id, agents.id])
  #expect(try verdicts() == [.unreviewed, .good, .needsWork])  // three was marked by hand
  let gone = #expect(throws: ReddleError.self) { try b.store.claim(a.id, by: "Codex") }
  #expect(gone!.message.contains("was removed"))
  try b.store.putBack(page)
  #expect(try left(v).count == 5 && verdicts() == [.needsWork, .good, .needsWork])

  // An agent's own notes stay, and so does the work they ask for.
  try b.store.setVerdict(two.id, .needsWork)
  func clear(_ vs: [String]) throws -> [String] { try b.store.clearNotes(b.store.reviewerNotes(versions: vs).map(\.id)).notes }
  #expect(try clear([v.id]).count == 4 && left(v) == [agents.id] && left(next) == [d.id])
  #expect(try verdicts() == [.unreviewed, .needsWork, .needsWork])
  #expect(try clear([v.id, next.id]) == [d.id] && left(next).isEmpty)
}
