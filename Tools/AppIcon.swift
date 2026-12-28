// Draws the app's icon, a slide in its mount with the picture lit from behind, as an Icon
// Composer document: an ivory mount, and a graphite one for when icons are dark.
//
//     swift Tools/AppIcon.swift PhotoLibrarian/AppIcon.icon
//
// The mount is the document's fill, so macOS cuts the icon's shape from it, lights its edge
// and makes the clear and tinted styles itself. The window and what's printed on the mount
// are pictures laid over it, a set for each mount. Change the drawing here and run it again,
// never the PNGs. To see a style without changing the Mac's own (Default, Dark, ClearLight,
// ClearDark, TintedLight, TintedDark):
//
//     "$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool" \
//         PhotoLibrarian/AppIcon.icon --export-image --output-file /tmp/dark.png \
//         --platform macOS --rendition Dark --width 512 --height 512 --scale 2

import AppKit
import SwiftUI

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xff) / 255, CGFloat((hex >> 8) & 0xff) / 255, CGFloat(hex & 0xff) / 255, a])!
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: r).cgPath
}
func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { $0.1 } as CFArray, locations: stops.map { $0.0 })!
}
let both: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

/// A shadow that falls inside a shape. dy is in pixels, negative is down the picture.
func innerShadow(_ ctx: CGContext, _ path: CGPath, _ color: CGColor, blur: CGFloat, dy: CGFloat) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let hole = CGMutablePath()
    hole.addRect(path.boundingBoxOfPath.insetBy(dx: -300, dy: -300))
    hole.addPath(path)
    ctx.setShadow(offset: CGSize(width: 0, height: dy), blur: blur, color: color)
    ctx.setFillColor(c(0x000000))
    ctx.addPath(hole); ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
}

func polygon(_ ctx: CGContext, _ r: CGRect, _ pts: [(CGFloat, CGFloat)], _ color: CGColor) {
    ctx.beginPath()
    for (i, p) in pts.enumerated() {
        let q = CGPoint(x: r.minX + p.0 * r.width, y: r.minY + p.1 * r.height)
        if i == 0 { ctx.move(to: q) } else { ctx.addLine(to: q) }
    }
    ctx.closePath(); ctx.setFillColor(color); ctx.fillPath()
}

/// The picture on the slide: the sun going down behind hills, over water.
func sunset(_ ctx: CGContext, _ r: CGRect) {
    let w = r.width, h = r.height
    let horizon = r.minY + 0.64 * h
    ctx.drawLinearGradient(gradient([(0, c(0x15175A)), (0.34, c(0x5A2A8F)), (0.62, c(0xD8407B)), (0.84, c(0xFF8A42)), (1, c(0xFFD070))]),
        start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: horizon), options: both)
    let sun = CGPoint(x: r.minX + 0.60 * w, y: horizon - 0.05 * h)
    ctx.saveGState()
    ctx.clip(to: CGRect(x: r.minX, y: r.minY, width: w, height: horizon - r.minY))
    ctx.setBlendMode(.screen)
    ctx.drawRadialGradient(gradient([(0, c(0xFFF3C0, 0.85)), (0.35, c(0xFFB25A, 0.45)), (1, c(0xFF7A3A, 0))]),
        startCenter: sun, startRadius: 0, endCenter: sun, endRadius: 0.55 * w, options: [])
    ctx.setBlendMode(.normal)
    ctx.setFillColor(c(0xFFF6D2))
    ctx.fillEllipse(in: CGRect(x: sun.x - 0.085 * w, y: sun.y - 0.085 * w, width: 0.17 * w, height: 0.17 * w))
    ctx.restoreGState()
    polygon(ctx, r, [(0, 0.54), (0.10, 0.47), (0.19, 0.53), (0.30, 0.44), (0.41, 0.53), (0.50, 0.58), (0.60, 0.60), (0.70, 0.56), (0.80, 0.48), (0.90, 0.54), (1, 0.50), (1, 0.65), (0, 0.65)], c(0x9A4F9E))
    polygon(ctx, r, [(0, 0.42), (0.09, 0.36), (0.18, 0.45), (0.27, 0.34), (0.38, 0.50), (0.47, 0.60), (0.54, 0.635), (0.72, 0.62), (0.81, 0.53), (0.91, 0.42), (1, 0.47), (1, 0.65), (0, 0.65)], c(0x4C2B76))
    ctx.saveGState()
    ctx.clip(to: CGRect(x: r.minX, y: horizon, width: w, height: r.maxY - horizon))
    ctx.drawLinearGradient(gradient([(0, c(0xF0A05C)), (0.22, c(0xB8477E)), (1, c(0x1E1348))]),
        start: CGPoint(x: 0, y: horizon), end: CGPoint(x: 0, y: r.maxY), options: both)
    for i in 0..<6 {
        let t = CGFloat(i)
        let bw = (0.26 - t * 0.036) * w, bh = 0.017 * h
        let y = horizon + (0.035 + t * 0.052) * h
        ctx.setFillColor(c(0xFFF0B8, 0.9 - t * 0.12))
        let bar = CGRect(x: sun.x - bw / 2, y: y, width: bw, height: bh)
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: bh / 2, cornerHeight: bh / 2, transform: nil)); ctx.fillPath()
    }
    ctx.restoreGState()
    polygon(ctx, r, [(0, 0.60), (0.07, 0.57), (0.16, 0.66), (0.25, 0.78), (0.33, 0.88), (0.42, 1.0), (0, 1.0)], c(0x140E2C))
    polygon(ctx, r, [(1, 0.70), (0.94, 0.72), (0.86, 0.83), (0.78, 0.93), (0.72, 1.0), (1, 1.0)], c(0x140E2C))
}

/// A slide's mount: ivory by day, graphite in the dark.
struct Mount {
    var top: UInt32, bottom: UInt32
    var wellTop: UInt32, wellBottom: UInt32
    var lineDark: CGFloat, lineLight: CGFloat
}
let ivory = Mount(top: 0xFDFCF9, bottom: 0xE4E0D6, wellTop: 0xB4AFA3, wellBottom: 0xFFFFFF, lineDark: 0.20, lineLight: 0.9)
let graphite = Mount(top: 0x565860, bottom: 0x2A2B30, wellTop: 0x131417, wellBottom: 0x70727A, lineDark: 0.42, lineLight: 0.10)

// The whole canvas is the mount: macOS cuts the icon's shape out of it and lifts it off the desk.
// Sizes are those of the first drawing, a mount 824 px across.
let side: CGFloat = 1024
let k = side / 824
let window: CGRect = {
    let w = 0.70 * side, h = w / 1.5
    return CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h)
}()

/// The opening in the mount, and the film behind it.
func drawWindow(_ ctx: CGContext, _ mount: Mount) {
    let radius = 20 * k
    let well = window.insetBy(dx: -9 * k, dy: -9 * k)
    ctx.saveGState()
    ctx.addPath(rounded(well, radius + 9 * k)); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, c(mount.wellTop)), (1, c(mount.wellBottom))]),
        start: CGPoint(x: 0, y: well.minY), end: CGPoint(x: 0, y: well.maxY), options: both)
    ctx.restoreGState()

    let film = rounded(window, radius)
    ctx.saveGState()
    ctx.addPath(film); ctx.clip()
    sunset(ctx, window)
    let mid = CGPoint(x: window.midX, y: window.midY)
    ctx.drawRadialGradient(gradient([(0, c(0x000000, 0)), (0.62, c(0x000000, 0)), (1, c(0x000000, 0.36))]),
        startCenter: mid, startRadius: 0, endCenter: mid, endRadius: hypot(window.width, window.height) / 2, options: [])
    ctx.beginPath()
    ctx.move(to: CGPoint(x: window.minX, y: window.minY)); ctx.addLine(to: CGPoint(x: window.minX + 0.52 * window.width, y: window.minY))
    ctx.addLine(to: CGPoint(x: window.minX + 0.22 * window.width, y: window.maxY)); ctx.addLine(to: CGPoint(x: window.minX, y: window.maxY))
    ctx.closePath(); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, c(0xFFFFFF, 0.16)), (1, c(0xFFFFFF, 0.02))]),
        start: CGPoint(x: window.minX, y: window.minY), end: CGPoint(x: window.minX + 0.4 * window.width, y: window.maxY), options: [])
    ctx.restoreGState()
    innerShadow(ctx, film, c(0x000000, 0.55), blur: 16 * k, dy: -8 * k)
}

/// What a mount has printed on it: the dot that says which way up it goes, and lines to write on.
func drawMarks(_ ctx: CGContext, _ mount: Mount) {
    let bandMid = (window.maxY + side) / 2
    let dot = CGRect(x: 0.135 * side - 0.034 * side, y: bandMid - 0.034 * side, width: 0.068 * side, height: 0.068 * side)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -2 * k), blur: 5 * k, color: c(0x000000, 0.28))
    ctx.setFillColor(c(0xFF5630)); ctx.fillEllipse(in: dot)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: dot); ctx.clip()
    let shine = CGPoint(x: dot.minX + dot.width * 0.35, y: dot.minY + dot.height * 0.3)
    ctx.drawRadialGradient(gradient([(0, c(0xFFFFFF, 0.38)), (1, c(0xFFFFFF, 0))]), startCenter: shine, startRadius: 0, endCenter: shine, endRadius: dot.width * 0.7, options: [])
    ctx.restoreGState()
    for dy in [-0.03 * side, 0.03 * side] {
        let bar = CGRect(x: 0.24 * side, y: bandMid + dy - 2 * k, width: window.maxX - 0.24 * side, height: 4 * k)
        ctx.setFillColor(c(0xFFFFFF, mount.lineLight))
        ctx.addPath(CGPath(roundedRect: bar.offsetBy(dx: 0, dy: 3.5 * k), cornerWidth: 2 * k, cornerHeight: 2 * k, transform: nil)); ctx.fillPath()
        ctx.setFillColor(c(0x000000, mount.lineDark))
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 2 * k, cornerHeight: 2 * k, transform: nil)); ctx.fillPath()
    }
}

/// A PNG of the canvas, drawn with the origin at the top left.
func png(_ path: String, _ draw: (CGContext) -> Void) {
    let ctx = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: side); ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
}
func colour(_ hex: UInt32) -> String {
    String(format: "srgb:%.5f,%.5f,%.5f,1.00000", Double((hex >> 16) & 0xff) / 255, Double((hex >> 8) & 0xff) / 255, Double(hex & 0xff) / 255)
}

guard CommandLine.arguments.count == 2 else {
    print("swift Tools/AppIcon.swift <AppIcon.icon>")
    exit(64)
}
let document = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: document + "/Assets", withIntermediateDirectories: true)
for (mount, suffix) in [(ivory, ""), (graphite, "-dark")] {
    png("\(document)/Assets/window\(suffix).png") { drawWindow($0, mount) }
    png("\(document)/Assets/marks\(suffix).png") { drawMarks($0, mount) }
}

func fill(_ mount: Mount) -> String {
    "{ \"linear-gradient\" : [ \"\(colour(mount.top))\", \"\(colour(mount.bottom))\" ] }"
}
/// A picture that's flat, not glass: the system would bend light through the photo.
func layer(_ name: String) -> String {
    """
            {
              "glass" : false,
              "image-name-specializations" : [
                { "value" : "\(name).png" },
                { "appearance" : "dark", "value" : "\(name)-dark.png" }
              ],
              "name" : "\(name)"
            }
    """
}
let json = """
    {
      "fill-specializations" : [
        { "value" : \(fill(ivory)) },
        { "appearance" : "dark", "value" : \(fill(graphite)) }
      ],
      "groups" : [
        {
          "layers" : [
    \(layer("marks")),
    \(layer("window"))
          ],
          "shadow" : { "kind" : "none", "opacity" : 0 },
          "specular" : false,
          "translucency" : { "enabled" : false, "value" : 0.5 }
        }
      ],
      "supported-platforms" : { "squares" : [ "macOS" ] }
    }

    """
try! json.write(toFile: document + "/icon.json", atomically: true, encoding: .utf8)
