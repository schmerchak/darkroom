// contrast <png> <x> <y> <w> <h> [label] [<x> <y> <w> <h> [label]]...
// contrast <png> --pixels <x1> <y1> <x2> <y2>
// The WCAG 2.x contrast in regions of a screenshot (appstate shot or
// snapshot). Coordinates are the PNG's pixels from its top left. In each
// region the most common color is the background and the color differing
// from it most, shared by at least 4 pixels, the foreground (see
// Contrast.sample). --pixels compares two single pixels: a line or an
// outline against what is beside it. Pixels are converted from the
// image's color space to sRGB first, as WCAG's formula expects.
import CoreGraphics
import Foundation
import ImageIO

func die(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(2) }

var args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else { die("usage: contrast <png> x y w h [label] ... | contrast <png> --pixels x1 y1 x2 y2") }
let path = args.removeFirst()
guard let src = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { die("cannot read \(path)") }
let (w, h) = (image.width, image.height)
var bytes = [UInt8](repeating: 0, count: w * h * 4)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
bytes.withUnsafeMutableBytes { buf in
  let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
}
func pixel(_ x: Int, _ y: Int) -> Contrast.RGB {
  let i = (y * w + x) * 4
  return Contrast.RGB(bytes: bytes[i], bytes[i + 1], bytes[i + 2])
}
func verdict(_ r: Double) -> String { r >= 4.5 ? "text ok" : r >= 3 ? "large/non-text only" : "BELOW 3:1" }

if args.first == "--pixels" {
  let n = args.dropFirst().compactMap { Int($0) }
  guard n.count == 4 else { die("--pixels x1 y1 x2 y2") }
  guard [n[0], n[2]].allSatisfy((0..<w).contains), [n[1], n[3]].allSatisfy((0..<h).contains) else {
    die("a point is outside the image, \(w) x \(h)")
  }
  let a = pixel(n[0], n[1]), b = pixel(n[2], n[3])
  print(String(format: "%@ vs %@  %.2f:1  %@", a.description, b.description, Contrast.ratio(a, b), verdict(Contrast.ratio(a, b))))
  exit(0)
}
while args.count >= 4 {
  let n = args.prefix(4).compactMap { Int($0) }
  guard n.count == 4 else { die("bad region \(args.prefix(4))") }
  args.removeFirst(4)
  var label = ""
  if let next = args.first, Int(next) == nil { label = args.removeFirst() }
  let x0 = max(0, n[0]), y0 = max(0, n[1]), x1 = max(x0, min(w, n[0] + n[2])), y1 = max(y0, min(h, n[1] + n[3]))
  var pixels: [Contrast.RGB] = []
  for y in y0..<y1 { for x in x0..<x1 { pixels.append(pixel(x, y)) } }
  guard let s = Contrast.sample(pixels) else { print("\(label): empty region"); continue }
  print(String(format: "%-28@ fg %@ on bg %@  %5.2f:1  %@", label, s.foreground.description, s.background.description,
               s.ratio, verdict(s.ratio)))
}
