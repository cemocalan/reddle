import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

public enum Media {
  public struct Info: Sendable { public var kind: CaptureKind; public var width, height: Int; public var duration: Double? }

  public static func isVideo(_ url: URL) -> Bool {
    guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
    return type.conforms(to: .movie) || type.conforms(to: .video)
  }

  /// Runs async work from synchronous code. Only used off the main actor's critical paths and in the CLI.
  static func wait<T>(_ body: @escaping @Sendable () async -> T) -> T {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var out: T?
    Task.detached {
      out = await body()
      done.signal()
    }
    done.wait()
    return out!
  }

  /// H.264 wants even sizes.
  private static func toMP4(_ url: URL) -> String {
    "Convert it first, for example: ffmpeg -i in.\(url.pathExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }) -vf 'scale=trunc(iw/2)*2:trunc(ih/2)*2' -pix_fmt yuv420p out.mp4"
  }

  public static func probe(_ url: URL) throws -> Info {
    if isVideo(url) {
      let info: Info? = wait {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
          let (size, transform) = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let r = CGRect(origin: .zero, size: size).applying(transform)
        let seconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        return Info(kind: .video, width: Int(abs(r.width).rounded()), height: Int(abs(r.height).rounded()), duration: seconds.isFinite ? seconds : 0)
      }
      guard let info else {
        throw ReddleError("\(url.lastPathComponent) is not a video macOS can play. \(toMP4(url))")
      }
      return info
    }
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
    else { throw ReddleError("\(url.lastPathComponent) is not an image or video this Mac can read") }
    // A moving GIF would show up as a still, and nobody would know why.
    if CGImageSourceGetCount(src) > 1, let type = CGImageSourceGetType(src).flatMap({ UTType($0 as String) }), [UTType.gif, .png, .webP].contains(type) {
      throw ReddleError("\(url.lastPathComponent) moves, so add it as a video. \(toMP4(url))")
    }
    let turned = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
    return Info(kind: .image, width: turned ? h : w, height: turned ? w : h, duration: nil)
  }

  /// Loads with EXIF orientation applied. `maxPixel` limits the long edge.
  public static func image(_ url: URL, maxPixel: Int? = nil) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    if (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1, maxPixel ?? .max >= max(w, h) {
      return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(maxPixel ?? .max, max(w, h)),
    ]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
  }

  public static func frame(_ url: URL, at time: Double, maxPixel: Int? = nil) -> CGImage? {
    wait {
      let asset = AVURLAsset(url: url)
      func grab(_ t: Double, exact: Bool) async -> CGImage? {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        if let maxPixel { gen.maximumSize = CGSize(width: maxPixel, height: maxPixel) }
        if exact { (gen.requestedTimeToleranceBefore, gen.requestedTimeToleranceAfter) = (.zero, .zero) }
        return try? await gen.image(at: CMTime(seconds: max(0, t), preferredTimescale: 6000)).image
      }
      if let hit = await grab(time, exact: true) { return hit }
      return await grab(time - 0.2, exact: false)  // the very end has no exact frame
    }
  }

  /// Exact frames from one video, for a sheet that shows movement. Leaves out what cannot be read and frames that repeat.
  public static func frames(_ url: URL, at times: [Double], maxPixel: Int) -> [(time: Double, image: CGImage)] {
    wait {
      let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
      gen.appliesPreferredTrackTransform = true
      gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
      (gen.requestedTimeToleranceBefore, gen.requestedTimeToleranceAfter) = (.zero, .zero)
      var out: [(time: Double, image: CGImage)] = [], seen: Set<Double> = []
      for t in times {
        guard let r = try? await gen.image(at: CMTime(seconds: max(0, t), preferredTimescale: 6000)), seen.insert(r.actualTime.seconds).inserted else { continue }
        out.append((r.actualTime.seconds, r.image))
      }
      return out
    }
  }

  /// Text on the image with positions in fractions.
  /// Accurate reading makes macOS prepare a model for every newly built binary, which takes about half a minute the
  /// first time. The app does that in the background. The CLI reads fast instead, so an agent never waits for it.
  public static func ocr(_ image: CGImage, accurate: Bool = false) throws -> [TextLine] {
    // Vision shrinks very tall pages until text is unreadable, so read them in overlapping slices.
    let w = image.width, h = image.height
    let slice = max(1, Int(Double(w) * 2.4))
    var lines: [TextLine] = []
    var top = 0
    while top < h {
      let height = min(slice, h - top)
      guard let part = image.cropping(to: CGRect(x: 0, y: top, width: w, height: height)) else { break }
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = accurate ? .accurate : .fast
      request.usesLanguageCorrection = false
      try VNImageRequestHandler(cgImage: part, options: [:]).perform([request])
      for obs in request.results ?? [] {
        guard let text = obs.topCandidates(1).first?.string else { continue }
        let b = obs.boundingBox
        let y = (Double(top) + (1 - b.maxY) * Double(height)) / Double(h)
        let seen = lines.contains { $0.text == text && abs($0.y - y) < 12 / Double(h) && abs($0.x - b.minX) < 0.02 }
        if !seen { lines.append(TextLine(text: text, x: b.minX, y: y, w: b.width, h: b.height * Double(height) / Double(h))) }
      }
      if top + height >= h { break }
      top += Int(Double(slice) * 0.9)
    }
    return lines
  }

  public static func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
      throw ReddleError("Could not write \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw ReddleError("Could not write \(url.path)") }
  }
}
