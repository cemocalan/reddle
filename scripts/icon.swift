// Both apps use the square iPhone artwork. Run: swift scripts/icon.swift out.iconset (or out.png).
import AppKit

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("icon.swift: \(message)\n".utf8))
  exit(1)
}

guard CommandLine.arguments.count == 2 else { fail("Expected an output iconset or PNG path.") }
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let artwork = root.appendingPathComponent("ios/Reddle/Assets.xcassets/AppIcon.appiconset/icon.png")
guard let data = try? Data(contentsOf: artwork),
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width == 1024, image.height == 1024,
      [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
else { fail("Expected an opaque 1024 × 1024 icon at \(artwork.path).") }

if out.pathExtension == "png" {
  if out.standardizedFileURL != artwork.standardizedFileURL { try data.write(to: out) }
  exit(0)
}

// iOS masks the artwork itself. The Mac icon needs a transparent margin, corners and a shadow.
func draw(_ px: Int) -> CGImage {
  let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  let k = CGFloat(px) / 1024
  c.scaleBy(x: k, y: k)
  let bounds = CGRect(x: 100, y: 100, width: 824, height: 824)
  let tile = CGPath(roundedRect: bounds, cornerWidth: 186, cornerHeight: 186, transform: nil)
  c.saveGState()
  c.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 22 * k,
              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28))
  c.addPath(tile)
  c.setFillColor(CGColor(srgbRed: 0.14, green: 0.15, blue: 0.17, alpha: 1))
  c.fillPath()
  c.restoreGState()
  c.addPath(tile)
  c.clip()
  c.interpolationQuality = .high
  c.draw(image, in: bounds)
  return c.makeImage()!
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let rep = NSBitmapImageRep(cgImage: draw(size * scale))
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
  }
}
