// Draws Flock's app icon ("Paper": the perch's coral crane on cream paper)
// from the same crane art the app uses, as a full-bleed 1024px square;
// macOS rounds the corners itself. Then writes every size the asset
// catalog needs.
//
// Usage (from the repo root):
//   mkdir -p build && swiftc -O -parse-as-library scripts/render-app-icon.swift Flock/Crane/CraneArt.swift -o build/render-app-icon \
//     && build/render-app-icon Flock/Assets.xcassets/AppIcon.appiconset
import AppKit

typealias RGB = (r: Double, g: Double, b: Double)

func shaded(_ c: RGB, _ shade: Double) -> RGB {
    let t = min(1, abs(shade)), target = shade < 0 ? 0.0 : 1.0
    return (c.r + (target - c.r) * t, c.g + (target - c.g) * t, c.b + (target - c.b) * t)
}
func cg(_ c: RGB, _ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha) }
func hex(_ h: UInt32) -> RGB { (Double((h >> 16) & 255) / 255, Double((h >> 8) & 255) / 255, Double(h & 255) / 255) }

let paperTop = hex(0xFBF6EC), paperBottom = hex(0xEFE4D0), craneTint = hex(0xE4573D)

func drawIcon(_ ctx: CGContext, side: CGFloat) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [cg(paperTop), cg(paperBottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: side), end: .zero, options: [])

    // The crane, its belly point (52, 76) in art units placed just below
    // centre, following CraneArt's rendering contract.
    let scale = side * 8.6 / 1024
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -scale * 1.6), blur: scale * 3.5, color: CGColor(gray: 0, alpha: 0.28))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.translateBy(x: side * 0.5, y: side * 0.3)
    ctx.scaleBy(x: scale, y: -scale)
    ctx.translateBy(x: -52, y: -76)
    let darkest = CraneArt.facets.map(\.shade).min() ?? 0
    for facet in CraneArt.facets {
        let path = CGMutablePath()
        path.addLines(between: facet.points)
        path.closeSubpath()
        let fill = cg(shaded(craneTint, facet.shade))
        ctx.setFillColor(fill)
        ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(fill); ctx.setLineWidth(1 / scale); ctx.setLineJoin(.round)
        ctx.addPath(path); ctx.strokePath()
        ctx.setStrokeColor(cg(shaded(craneTint, darkest), CGFloat(CraneArt.strokeOpacity)))
        ctx.setLineWidth(1.6 / scale)
        ctx.addPath(path); ctx.strokePath()
    }
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

// Compiled with CraneArt.swift, so it needs an explicit entry point.
@main
enum RenderAppIcon {
    static func main() throws {
        let out = CommandLine.arguments.dropFirst().first ?? "."
        for side in [16, 32, 64, 128, 256, 512, 1024] {
            let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .high
            drawIcon(ctx, side: CGFloat(side))
            let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
            try png.write(to: URL(fileURLWithPath: "\(out)/icon_\(side).png"))
        }
        print("Wrote icon_16…icon_1024.png to \(out)")
    }
}
