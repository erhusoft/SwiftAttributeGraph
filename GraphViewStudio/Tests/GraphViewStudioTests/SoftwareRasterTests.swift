import AppKit
import XCTest
@testable import GraphViewStudio

/// The software rasterizer of the force graph: its pixels, its color spaces and the reuse of an unchanged image.
final class SoftwareRasterTests: XCTestCase {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// A deterministic set of segments: long and short, both axes, partly outside the image, some on whole pixels.
    private static func segments(count: Int, width: Double, height: Double, seed: UInt64) -> [(CGPoint, CGPoint)] {
        var state = seed
        func random() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        var result: [(CGPoint, CGPoint)] = []
        for index in 0..<count {
            let a = CGPoint(x: random() * (width + 40) - 20, y: random() * (height + 40) - 20)
            var b = CGPoint(x: random() * (width + 40) - 20, y: random() * (height + 40) - 20)
            switch index % 7 {
            case 0: b.y = a.y // horizontal
            case 1: b.x = a.x // vertical
            case 2: b = CGPoint(x: a.x + random() * 6 - 3, y: a.y + random() * 6 - 3) // short
            case 3: b = CGPoint(x: (b.x).rounded(), y: (b.y).rounded())
            default: break
            }
            result.append((a, b))
        }
        return result
    }

    private static func pixels(of image: CGImage) -> [UInt32] {
        let data = image.dataProvider!.data! as Data
        return data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
    }

    /// Every segment and style the force graph uses (thin, thick, dashed, steep, clipped), in one and in many bands, gives
    /// the same pixels as the original per-pixel rasterizer.
    func testLinesMatchTheReferenceRasterizer() throws {
        for (scale, count, seed) in [(1.0, 40, UInt64(1)), (2.0, 900, 2), (1.0, 2_500, 3)] {
            let bounds = CGRect(x: 10, y: 20, width: 157, height: 93)
            var raster = SoftwareRaster(bounds: bounds, scale: scale)
            let colors = [NSColor.systemTeal.withAlphaComponent(0.14), NSColor.systemPink.withAlphaComponent(0.5),
                          NSColor.white.withAlphaComponent(0.9), NSColor.systemYellow.withAlphaComponent(0.2)]
            let styles = [
                raster.addStyle(color: colors[0], width: 0.35),
                raster.addStyle(color: colors[1], width: 1.4),
                raster.addStyle(color: colors[2], width: 3.2),
                raster.addStyle(color: colors[3], width: 0.8, dash: (4, 3)),
            ]
            let segments = Self.segments(count: count, width: bounds.width, height: bounds.height, seed: seed)
            for (index, segment) in segments.enumerated() {
                raster.add(CGPoint(x: segment.0.x + bounds.minX, y: segment.0.y + bounds.minY),
                           CGPoint(x: segment.1.x + bounds.minX, y: segment.1.y + bounds.minY), style: styles[index % styles.count])
            }
            let image = try XCTUnwrap(raster.makeImage())
            let expected = ReferenceRaster.render(raster)
            let actual = Self.pixels(of: image)
            XCTAssertEqual(actual.count, expected.count)
            let differing = zip(actual, expected).filter { $0 != $1 }.count
            XCTAssertEqual(differing, 0, "\(differing) of \(expected.count) pixels differ at \(scale)× with \(count) segments")
            XCTAssertGreaterThan(expected.filter { $0 != 0 }.count, expected.count / 20, "The test draws something")
        }
    }

    /// Sprites are stamped over the lines, in order, like before.
    func testSpritesMatchTheReferenceRasterizer() throws {
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 80)
        var raster = SoftwareRaster(bounds: bounds, scale: 2)
        let style = raster.addStyle(color: NSColor.systemGreen.withAlphaComponent(0.3), width: 1)
        for index in 0..<500 {
            raster.add(CGPoint(x: Double(index % 120), y: 0), CGPoint(x: Double((index * 7) % 120), y: 80), style: style)
        }
        let sprite = try XCTUnwrap(RasterSprite(width: 9, height: 9) { context in
            context.setFillColor(NSColor.systemOrange.withAlphaComponent(0.7).cgColor)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 9, height: 9))
        })
        for index in 0..<60 { raster.addSprite(sprite, centeredAt: CGPoint(x: Double(index * 2) - 3, y: Double(index % 9) * 10)) }
        let actual = Self.pixels(of: try XCTUnwrap(raster.makeImage()))
        XCTAssertEqual(actual, ReferenceRaster.render(raster))
    }

    /// An image is drawn in the destination's color space, so Core Graphics blends it without converting every pixel.
    func testImageUsesTheDrawingColorSpace() throws {
        let displayP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: displayP3,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        XCTAssertEqual(SoftwareRaster.drawingSpace(of: context), displayP3)
        XCTAssertNotNil(SoftwareRasterConversion.to(displayP3))
        XCTAssertNil(SoftwareRasterConversion.to(Self.sRGB))
        // A context without an RGB space (or with extended range) gets sRGB.
        let gray = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        XCTAssertEqual(SoftwareRaster.drawingSpace(of: gray), Self.sRGB)
        // Spaces with another tone curve are left to Core Graphics: the image stays sRGB.
        for name in [CGColorSpace.genericRGBLinear, CGColorSpace.adobeRGB1998] {
            let space = try XCTUnwrap(CGColorSpace(name: name))
            XCTAssertNil(SoftwareRasterConversion.to(space), name as String)
            XCTAssertEqual(SoftwareRaster(bounds: .zero, scale: 1, colorSpace: space).imageSpace, Self.sRGB)
        }
        XCTAssertNotNil(SoftwareRasterConversion.to(displayP3), "Display P3 again, after other spaces")
    }

    /// Blending in sRGB and converting each band gives what Core Graphics gives when it converts the sRGB image:
    /// translucent links over each other, sprites and fills, at 1× and 2×.
    func testConvertedImageMatchesCoreGraphicsConversion() throws {
        let displayP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        for scale in [1, 2] as [CGFloat] {
            let bounds = CGRect(x: 0, y: 0, width: 160, height: 120)
            func raster(_ space: CGColorSpace) -> SoftwareRaster {
                var raster = SoftwareRaster(bounds: bounds, scale: scale, colorSpace: space)
                let cyan = raster.addStyle(color: NSColor(srgbRed: 0.2, green: 0.8, blue: 0.95, alpha: 0.16), width: 1)
                let red = raster.addStyle(color: NSColor(srgbRed: 1, green: 0.1, blue: 0.2, alpha: 0.5), width: 2.5)
                raster.addFill([CGPoint(x: 20, y: 10), CGPoint(x: 150, y: 30), CGPoint(x: 60, y: 110)],
                               color: NSColor(srgbRed: 0.3, green: 0.9, blue: 0.4, alpha: 0.09))
                for index in 0..<900 {
                    // Spread over the image, the same in every raster.
                    let from = CGPoint(x: CGFloat((index * 37) % 161), y: CGFloat((index * 53 + index / 7) % 121))
                    raster.add(CGPoint(x: 80, y: 60), from, style: index % 7 == 0 ? red : cyan)
                }
                return raster
            }
            let converted = raster(displayP3), plain = raster(Self.sRGB)
            let width = Int(160 * scale), height = Int(120 * scale)
            func composite(_ image: CGImage) throws -> [UInt32] {
                let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                      space: displayP3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(CGColor(srgbRed: 0.07, green: 0.08, blue: 0.1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return Self.pixels(of: try XCTUnwrap(context.makeImage()))
            }
            let ours = try XCTUnwrap(converted.makeImage()), theirs = try XCTUnwrap(plain.makeImage())
            XCTAssertEqual(ours.colorSpace, displayP3)
            XCTAssertEqual(theirs.colorSpace, Self.sRGB)
            let a = try composite(ours), b = try composite(theirs)
            var worst = 0, overOne = 0
            for (x, y) in zip(a, b) {
                var difference = 0
                for shift in stride(from: 0, to: 24, by: 8) {
                    difference = max(difference, abs(Int((x >> UInt32(shift)) & 0xFF) - Int((y >> UInt32(shift)) & 0xFF)))
                }
                worst = max(worst, difference)
                if difference > 1 { overOne += 1 }
            }
            XCTAssertLessThanOrEqual(worst, 3, "\(scale)x")
            XCTAssertLessThan(Double(overOne) / Double(a.count), 0.01, "\(scale)x")
        }
    }

    /// Drawing what was drawn before reuses the image; any change renders a new one.
    func testUnchangedRasterReusesItsImage() throws {
        let cache = SoftwareRasterCache()
        func make(_ shift: CGFloat, width: CGFloat = 1) -> SoftwareRaster {
            var raster = SoftwareRaster(bounds: CGRect(x: 0, y: 0, width: 50, height: 50), scale: 1)
            let style = raster.addStyle(color: .white, width: width)
            raster.add(CGPoint(x: 0, y: shift), CGPoint(x: 50, y: 40), style: style)
            return raster
        }
        let first = try XCTUnwrap(cache.image(for: make(1)))
        XCTAssertTrue(first === cache.image(for: make(1)))
        XCTAssertEqual(cache.renderCount, 1)
        XCTAssertFalse(first === cache.image(for: make(2)))
        XCTAssertFalse(first === cache.image(for: make(1, width: 2)))
        XCTAssertEqual(cache.renderCount, 3)
        // Sprites count by identity: a different sprite with the same size is a different image.
        var stamped = make(1)
        let sprite = try XCTUnwrap(RasterSprite(width: 3, height: 3) { $0.fill(CGRect(x: 0, y: 0, width: 3, height: 3)) })
        stamped.addSprite(sprite, centeredAt: CGPoint(x: 10, y: 10))
        _ = cache.image(for: stamped)
        XCTAssertEqual(cache.renderCount, 4)
        _ = cache.image(for: stamped)
        XCTAssertEqual(cache.renderCount, 4)
        var other = make(1)
        other.addSprite(try XCTUnwrap(RasterSprite(width: 3, height: 3) { _ in }), centeredAt: CGPoint(x: 10, y: 10))
        _ = cache.image(for: other)
        XCTAssertEqual(cache.renderCount, 5)
    }
}

extension SoftwareRasterTests {
    /// A polygon filled in software covers the pixels Core Graphics' anti-aliased `fillPath` covers: within two levels
    /// but at a few edge pixels (at most 5 levels when written): convex and concave, clipped by the image, at 1× and 2×,
    /// in one band and in many.
    func testFillsMatchCoreGraphics() throws {
        func star(center: CGPoint, radius: CGFloat, points: Int) -> [CGPoint] {
            (0..<(points * 2)).map { index in
                let angle = CGFloat(index) * .pi / CGFloat(points) + 0.3
                let r = index.isMultiple(of: 2) ? radius : radius * 0.45
                return CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            }
        }
        func circle(center: CGPoint, radius: CGFloat) -> [CGPoint] {
            (0..<300).map { CGPoint(x: center.x + cos(CGFloat($0) * .pi / 150) * radius, y: center.y + sin(CGFloat($0) * .pi / 150) * radius) }
        }
        let size = CGSize(width: 160, height: 110)
        let fills: [([CGPoint], NSColor)] = [
            (circle(center: CGPoint(x: 60, y: 50), radius: 45.3), NSColor.systemBlue.withAlphaComponent(0.09)),
            (star(center: CGPoint(x: 110, y: 60), radius: 60, points: 7), NSColor.systemOrange.withAlphaComponent(0.5)),
            (circle(center: CGPoint(x: 150, y: -5), radius: 30), NSColor.white),
            ([CGPoint(x: 10.25, y: 90.5), CGPoint(x: 70.75, y: 99.2), CGPoint(x: 20.1, y: 104.9)], NSColor.systemGreen.withAlphaComponent(0.8)),
        ]
        for scale in [1.0, 2.0] {
            for extraLines in [0, 600] {
                let bounds = CGRect(origin: .zero, size: size)
                var raster = SoftwareRaster(bounds: bounds, scale: scale)
                for (polygon, color) in fills { raster.addFill(polygon, color: color) }
                // Far outside the image, so they draw nothing but split the image into bands.
                let style = raster.addStyle(color: .white, width: 1)
                for index in 0..<extraLines { raster.add(CGPoint(x: -50, y: Double(index)), CGPoint(x: -40, y: Double(index)), style: style) }
                let actual = Self.pixels(of: try XCTUnwrap(raster.makeImage()))
                let width = Int(size.width * scale), height = Int(size.height * scale)
                var expected = [UInt32](repeating: 0, count: width * height)
                expected.withUnsafeMutableBytes { bytes in
                    let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                            space: Self.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    // Rows from the top, like the raster.
                    context.translateBy(x: 0, y: CGFloat(height))
                    context.scaleBy(x: scale, y: -scale)
                    for (polygon, color) in fills {
                        context.addLines(between: polygon)
                        context.closePath()
                        context.setFillColor(color.cgColor)
                        context.fillPath()
                    }
                }
                var worst = 0
                var differing = 0
                for (a, b) in zip(actual, expected) where a != b {
                    var largest = 0
                    for channel in 0..<4 {
                        let shift = UInt32(channel * 8)
                        let left = Int((a >> shift) & 0xFF), right = Int((b >> shift) & 0xFF)
                        largest = max(largest, abs(left - right))
                    }
                    worst = max(worst, largest)
                    if largest > 2 { differing += 1 }
                }
                XCTAssertLessThanOrEqual(worst, 8, "at \(scale)×, \(extraLines) lines")
                // Only edge pixels may differ by more than two levels (Core Graphics samples coverage, this computes it).
                XCTAssertLessThan(Double(differing) / Double(actual.count), 0.002, "at \(scale)×, \(extraLines) lines")
                XCTAssertGreaterThan(actual.filter { $0 != 0 }.count, actual.count / 3)
            }
        }
    }

    /// Fills are drawn under the lines, in the order they were added, and count in the content an image is reused for.
    func testFillsAreDrawnFirstAndCached() throws {
        let bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        var raster = SoftwareRaster(bounds: bounds, scale: 1)
        let style = raster.addStyle(color: .white, width: 2)
        raster.add(CGPoint(x: 0, y: 10), CGPoint(x: 20, y: 10), style: style)
        raster.addFill([CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 20), CGPoint(x: 0, y: 20)], color: .black)
        let pixels = Self.pixels(of: try XCTUnwrap(raster.makeImage()))
        XCTAssertEqual(pixels[10 * 20 + 10], 0xFFFF_FFFF, "The line covers the fill")
        XCTAssertEqual(pixels[2 * 20 + 2], 0xFF00_0000)
        let cache = SoftwareRasterCache()
        _ = cache.image(for: raster)
        _ = cache.image(for: raster)
        var moved = SoftwareRaster(bounds: bounds, scale: 1)
        _ = moved.addStyle(color: .white, width: 2)
        moved.add(CGPoint(x: 0, y: 10), CGPoint(x: 20, y: 10), style: style)
        moved.addFill([CGPoint(x: 1, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 20), CGPoint(x: 0, y: 20)], color: .black)
        _ = cache.image(for: moved)
        XCTAssertEqual(cache.renderCount, 2)
    }
}

extension SoftwareRasterTests {
    /// A drawing asked for twice in a row is kept as an image; one that changes is drawn directly; both look the same.
    func testCachedDrawingKeepsWhatRepeats() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        func canvas() throws -> CGContext {
            let context = try XCTUnwrap(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: 2, y: 2)
            return context
        }
        func dots(_ context: CGContext, _ start: CGFloat) {
            for x in stride(from: start, to: 60, by: 7) {
                for y in stride(from: start, to: 40, by: 7) { context.addRect(CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2)) }
            }
            context.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.9, alpha: 0.8))
            context.fillPath()
        }
        let drawing = CachedDrawing<CGFloat>()
        let rect = CGRect(x: 0, y: 0, width: 60, height: 40)
        var images: [[UInt32]] = []
        for (start, renders) in [(1.3, 0), (1.3, 1), (1.3, 1), (2.1, 1), (1.3, 1), (1.3, 2)] as [(CGFloat, Int)] {
            let context = try canvas()
            drawing.draw(in: context, rect: rect, key: start) { context, _ in dots(context, start) }
            XCTAssertEqual(drawing.renderCount, renders, "\(start)")
            images.append(Self.pixels(of: try XCTUnwrap(context.makeImage())))
        }
        let direct = try canvas()
        dots(direct, 1.3)
        let expected = Self.pixels(of: try XCTUnwrap(direct.makeImage()))
        for index in [0, 1, 2, 4, 5] {
            var worst = 0
            for (a, b) in zip(images[index], expected) {
                for shift in stride(from: 0, to: 32, by: 8) {
                    worst = max(worst, abs(Int((a >> UInt32(shift)) & 0xFF) - Int((b >> UInt32(shift)) & 0xFF)))
                }
            }
            XCTAssertLessThanOrEqual(worst, 2, "frame \(index)")
        }
    }
}

/// The rasterizer as first written: one pixel at a time over the whole image, kept to check faster versions against.
enum ReferenceRaster {
    static func render(_ raster: SoftwareRaster) -> [UInt32] {
        let width = raster.pixelWidth, height = raster.pixelHeight
        var pixels = [UInt32](repeating: 0, count: width * height)
        let shades = raster.styles.map { style in (0...255).map { multiply(style.color, UInt32($0)) } }
        for index in 0..<raster.segmentCount {
            let styleIndex = Int(raster.styleOf[index])
            let style = raster.styles[styleIndex]
            var x0 = raster.coordinates[index * 4], y0 = raster.coordinates[index * 4 + 1]
            var x1 = raster.coordinates[index * 4 + 2], y1 = raster.coordinates[index * 4 + 3]
            let half = style.width * 0.5 + 1.5
            if max(y0, y1) < -half || min(y0, y1) > Float(height) + half { continue }
            if max(x0, x1) < -half || min(x0, x1) > Float(width) + half { continue }
            let dx = x1 - x0, dy = y1 - y0
            let length = (dx * dx + dy * dy).squareRoot()
            guard length > 1e-4 else { continue }
            if abs(dx) >= abs(dy) {
                var start: Float = 0
                if x0 > x1 { swap(&x0, &x1); swap(&y0, &y1); start = length }
                major(&pixels, width: width, a0: x0, b0: y0, a1: x1, b1: y1, length: length, dashFromEnd: start > 0, style: style,
                      shades: shades[styleIndex], majorLimit: width, minorLimit: height, transposed: false)
            } else {
                var start: Float = 0
                if y0 > y1 { swap(&x0, &x1); swap(&y0, &y1); start = length }
                major(&pixels, width: width, a0: y0, b0: x0, a1: y1, b1: x1, length: length, dashFromEnd: start > 0, style: style,
                      shades: shades[styleIndex], majorLimit: height, minorLimit: width, transposed: true)
            }
        }
        for stamp in 0..<raster.stampCount {
            let sprite = raster.sprites[Int(raster.stamps[stamp * 3])]
            let left = Int(raster.stamps[stamp * 3 + 1]), top = Int(raster.stamps[stamp * 3 + 2])
            for row in max(top, 0)..<min(top + sprite.height, height) {
                for column in max(left, 0)..<max(max(left, 0), min(left + sprite.width, width)) {
                    let color = sprite.pixels[(sprite.height - 1 - (row - top)) * sprite.width + column - left]
                    let alpha = color >> 24
                    if alpha == 0 { continue }
                    let offset = row * width + column
                    pixels[offset] = alpha == 255 ? color : color &+ multiply(pixels[offset], 255 - alpha)
                }
            }
        }
        return pixels
    }

    private static func major(_ pixels: inout [UInt32], width: Int, a0: Float, b0: Float, a1: Float, b1: Float, length: Float,
                              dashFromEnd: Bool, style: SoftwareRaster.Style, shades: [UInt32], majorLimit: Int, minorLimit: Int,
                              transposed: Bool) {
        let slope = (b1 - b0) / max(a1 - a0, 1e-6)
        let secant = length / max(a1 - a0, 1e-6)
        let thickness = min(style.width * secant, style.width * 4 + 2)
        let halfThickness = thickness * 0.5
        let first = Int(max(0, a0.rounded(.down)))
        let last = Int(min(Float(majorLimit - 1), a1.rounded(.down)))
        guard first <= last else { return }
        for major in first...last {
            let cellStart = Float(major), cellEnd = cellStart + 1
            let from = max(a0, cellStart), to = min(a1, cellEnd)
            let along = to - from
            guard along > 0 else { continue }
            let middle = (from + to) * 0.5
            if let dash = style.dash {
                let travelled = (middle - a0) * secant
                let distance = dashFromEnd ? length - travelled : travelled
                let period = dash.on + dash.off
                if period > 0 && distance.truncatingRemainder(dividingBy: period) >= dash.on { continue }
            }
            let center = b0 + slope * (middle - a0)
            let low = center - halfThickness, high = center + halfThickness
            var minor = Int(low.rounded(.down))
            let minorEnd = Int(high.rounded(.down))
            while minor <= minorEnd {
                if minor >= 0 && minor < minorLimit {
                    let covered = min(high, Float(minor + 1)) - max(low, Float(minor))
                    let coverage = min(1, covered * along)
                    if coverage > 0.002 {
                        let offset = transposed ? major * width + minor : minor * width + major
                        let shade = shades[Int(coverage * 255 + 0.5)]
                        pixels[offset] = shade &+ multiply(pixels[offset], 255 - (shade >> 24))
                    }
                }
                minor += 1
            }
        }
    }

    static func multiply(_ color: UInt32, _ factor: UInt32) -> UInt32 {
        var rb = (color & 0x00FF_00FF) &* factor &+ 0x0080_0080
        rb = ((rb &+ ((rb >> 8) & 0x00FF_00FF)) >> 8) & 0x00FF_00FF
        var ga = ((color >> 8) & 0x00FF_00FF) &* factor &+ 0x0080_0080
        ga = ((ga &+ ((ga >> 8) & 0x00FF_00FF)) >> 8) & 0x00FF_00FF
        return rb | ga << 8
    }
}
