/// Picks the colour that best represents an app icon, for tinting its crane.
/// Pure, unit-tested: it works on raw RGBA bytes, so the AppKit side only has
/// to draw the icon into a small bitmap.
enum IconTint {
    /// The most prominent saturated colour in the image, as 0xRRGGBB.
    ///
    /// Opaque pixels are grouped by hue into 24 bins, each weighted by how
    /// saturated and opaque it is, so a small bright logo beats a large dull
    /// background (Spotify's green on black). The winning bin's pixels are
    /// averaged. An icon with no real colour (System Settings) gets the
    /// average of its opaque pixels instead, which is some grey.
    ///
    /// - Parameter rgba: `width * height * 4` bytes, premultiplied or not.
    static func dominantColor(rgba: [UInt8], width: Int, height: Int) -> UInt32? {
        let count = width * height
        guard count > 0, rgba.count >= count * 4 else { return nil }

        let binCount = 24
        var weight = [Double](repeating: 0, count: binCount)
        var sums = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: binCount)
        var plain = (r: 0.0, g: 0.0, b: 0.0, n: 0.0)

        for i in 0..<count {
            let a = Double(rgba[i * 4 + 3]) / 255
            guard a > 0.5 else { continue }
            // Undo premultiplication, if any; harmless when there's none
            // because opaque pixels dominate.
            let r = min(1, Double(rgba[i * 4]) / 255 / a)
            let g = min(1, Double(rgba[i * 4 + 1]) / 255 / a)
            let b = min(1, Double(rgba[i * 4 + 2]) / 255 / a)
            plain = (plain.r + r, plain.g + g, plain.b + b, plain.n + 1)

            let (hue, saturation, brightness) = hsb(r, g, b)
            // Skip greys, near-blacks and near-whites: they say nothing
            // about the app.
            guard saturation > 0.3, brightness > 0.25 else { continue }
            let bin = min(binCount - 1, Int(hue * Double(binCount)))
            let w = saturation * brightness * a
            weight[bin] += w
            sums[bin] = (sums[bin].r + r * w, sums[bin].g + g * w, sums[bin].b + b * w)
        }

        // Ignore colour that covers almost nothing (a few anti-aliased edge
        // pixels): it needs at least 3% of the pixels' worth of weight.
        if let best = weight.indices.max(by: { weight[$0] < weight[$1] }),
           weight[best] > Double(count) * 0.03 {
            let w = weight[best]
            return pack(sums[best].r / w, sums[best].g / w, sums[best].b / w)
        }
        guard plain.n > 0 else { return nil }
        return pack(plain.r / plain.n, plain.g / plain.n, plain.b / plain.n)
    }

    /// Hue in 0..<1, saturation and brightness in 0...1.
    static func hsb(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let maxC = max(r, g, b), minC = min(r, g, b)
        let delta = maxC - minC
        let saturation = maxC == 0 ? 0 : delta / maxC
        guard delta > 0 else { return (0, saturation, maxC) }
        var hue: Double
        if maxC == r {
            hue = (g - b) / delta
        } else if maxC == g {
            hue = (b - r) / delta + 2
        } else {
            hue = (r - g) / delta + 4
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (min(hue, 0.999_999), saturation, maxC)
    }

    static func pack(_ r: Double, _ g: Double, _ b: Double) -> UInt32 {
        func byte(_ v: Double) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
        return byte(r) << 16 | byte(g) << 8 | byte(b)
    }
}
