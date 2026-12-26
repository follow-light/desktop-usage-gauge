#!/usr/bin/env swift
// From the repository root: swift scripts/render-frames.swift
// Generate only transparent decorative layers. Both runtimes reuse these without
// rebuilding paths, clipping the background into the asset or rasterizing the type.
import AppKit

private typealias Point = (CGFloat, CGFloat)

private struct Frame {
    let g: CGContext
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let pixels = 528

    init() {
        let n = Self.pixels
        g = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 4 * n,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        g.translateBy(x: 0, y: CGFloat(n))
        g.scaleBy(x: CGFloat(n) / 176, y: -CGFloat(n) / 176)
    }

    func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        let components: [CGFloat] = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
        return CGColor(colorSpace: space, components: components + [alpha])!
    }

    func path(_ points: [Point], closed: Bool = true) -> CGPath {
        let shape = CGMutablePath()
        shape.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        if closed { shape.closeSubpath() }
        return shape
    }

    func polygon(_ points: [Point], _ hex: Int, _ alpha: CGFloat = 1) {
        g.addPath(path(points))
        g.setFillColor(color(hex, alpha))
        g.fillPath()
    }

    func line(_ points: [Point], _ hex: Int, _ width: CGFloat = 1, _ alpha: CGFloat = 1) {
        stroke(path(points, closed: false), hex, width, alpha)
    }

    func stroke(_ shape: CGPath, _ hex: Int, _ width: CGFloat, _ alpha: CGFloat = 1) {
        g.addPath(shape)
        g.setStrokeColor(color(hex, alpha))
        g.setLineWidth(width)
        g.strokePath()
    }

    func jewel(_ x: CGFloat, _ y: CGFloat, radius r: CGFloat, color: Int) {
        polygon([(x - r, y), (x, y - r), (x + r, y), (x, y + r)], color)
        polygon([(x - r, y), (x, y - r), (x, y + 0.2)], 0xffffff, 0.72)
        polygon([(x, y + r), (x + r, y), (x, y)], 0x14051b, 0.33)
    }

    func reflected(horizontal: Bool = false, vertical: Bool = false, _ draw: () -> Void) {
        g.saveGState()
        defer { g.restoreGState() }
        g.translateBy(x: horizontal ? 176 : 0, y: vertical ? 176 : 0)
        g.scaleBy(x: horizontal ? -1 : 1, y: vertical ? -1 : 1)
        draw()
    }

    func chamfer(_ inset: CGFloat, _ cut: CGFloat) -> CGPath {
        let b = 176 - inset
        return path([(inset, cut), (cut, inset), (176 - cut, inset), (b, cut),
                     (b, 176 - cut), (176 - cut, b), (cut, b), (inset, 176 - cut)])
    }

    func rounded(_ inset: CGFloat) -> CGPath {
        let r = 22 - inset
        return CGPath(roundedRect: CGRect(x: inset, y: inset, width: 176 - 2 * inset, height: 176 - 2 * inset),
                      cornerWidth: r, cornerHeight: r, transform: nil)
    }

    /// An even-odd clip leaves the whole display cutout transparent.
    func rim(outer: CGPath, inner: CGPath, stops: [Int]) {
        g.saveGState()
        g.addPath(outer)
        g.addPath(inner)
        g.clip(using: .evenOdd)
        let colors = stops.map { color($0) } as CFArray
        let metal = CGGradient(colorsSpace: space, colors: colors, locations: nil)!
        g.drawLinearGradient(metal, start: CGPoint(x: 24, y: -5), end: CGPoint(x: 117, y: 181),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }

    func armor(_ stops: [Int], shadow: Int, edge: Int) {
        let aperture = chamfer(4.5, 16)
        rim(outer: chamfer(0, 11), inner: aperture, stops: stops)
        stroke(chamfer(0.5, 11.3), edge, 1)
        stroke(aperture, shadow, 1.6)
        stroke(chamfer(3.45, 15.6), edge, 0.55, 0.78)
    }

    func mecha() {
        armor([0xffffff, 0xb0bfd1, 0xf8fcff, 0xa8b6c9, 0xeff6ff, 0x96a5bb],
              shadow: 0x0b1a32, edge: 0xffffff)
        for flip in [false, true] {
            reflected(horizontal: flip) {
                polygon([(0, 26), (0, 68), (5, 63), (5, 36)], 0x264d8c)
                line([(1, 29), (1, 65)], 0x60baff)
                for y: CGFloat in [18, 78, 136, 158] {
                    g.setFillColor(color(0x485570))
                    g.fillEllipse(in: CGRect(x: 1, y: y - 1.4, width: 2.8, height: 2.8))
                    line([(1.5, y + 0.6), (3.2, y - 0.6)], 0xf1f5ff, 0.7)
                }
                line([(22, 0), (26, 4)], 0x667091)
                line([(38, 176), (42, 172)], 0x667091)
            }
        }
        polygon([(126, 0.8), (154, 0.8), (150, 4), (122, 4)], 0xdb2b35)
        polygon([(61, 171.7), (115, 171.7), (112, 175.3), (58, 175.3)], 0x132138)
        for x in stride(from: CGFloat(61), through: 109, by: 6) {
            polygon([(x, 175), (x + 2.6, 172), (x + 5.8, 172), (x + 3.2, 175)], 0xffd44d)
        }
    }

    func eva() {
        armor([0xb480ff, 0x502388, 0x8452cb, 0x311052, 0x9463dc, 0x45247c],
              shadow: 0x0b0412, edge: 0xc291f9)
        for flip in [false, true] {
            reflected(horizontal: flip) {
                polygon([(0, 12), (12, 0), (33, 0), (26, 5), (17, 5), (5, 19), (0, 35)], 0x240d42)
                polygon([(0, 12), (12, 0), (26, 0), (20, 3), (15, 3), (3, 17), (0, 25)], 0xb4ff27)
                line([(2, 25), (5, 20), (5, 51), (1, 58)], 0x130622, 1.6)
                polygon([(0, 61), (5, 54), (5, 98), (0, 108)], 0xb0fc2b)
                line([(1, 65), (1, 98)], 0xf1ffb2, 0.7)
                polygon([(0, 116), (4, 110), (4, 133), (0, 140)], 0x260936)
                for y: CGFloat in [116, 122, 128] {
                    line([(0, y + 3.6), (4, y)], 0x9962dd, 1.35)
                }
                polygon([(0, 148), (6, 157), (6, 161), (17, 171), (35, 171),
                         (41, 176), (11, 176), (0, 165)], 0x7732be)
                line([(1, 159), (1, 164), (12, 175), (30, 175)], 0xbb8aff)
                line([(19, 173), (28, 173)], 0xb1ff35, 2)
            }
        }
        polygon([(66, 0), (113, 0), (109, 4), (62, 4)], 0x25103a)
        polygon([(79, 0.8), (101, 0.8), (98, 3.3), (76, 3.3)], 0xb1ff35)
        polygon([(46, 176), (52, 170.7), (130, 170.7), (124, 176)], 0x231135)
        for x in stride(from: CGFloat(60), through: 112, by: 7) {
            polygon([(x, 175), (x + 3, 171.5), (x + 7.4, 171.5), (x + 4.4, 175)], 0xff8531)
        }
    }

    func bujin() {
        armor([0x939da5, 0x17232a, 0x49525d, 0x0a0e11, 0x434c55, 0xa5adb5],
              shadow: 0x020305, edge: 0xe4e9ed)
        for flip in [false, true] {
            reflected(horizontal: flip) {
                polygon([(0, 12), (12, 0), (41, 0), (31, 4.5), (14, 4.5), (0, 21)], 0x151b20)
                polygon([(1, 12), (12, 0.7), (34, 0.7), (26, 3.6), (13, 3.6), (1, 18)], 0xc0f72d)
                line([(2, 33), (2, 56)], 0xb1e930, 1.5)
                for y in stride(from: CGFloat(119), through: 144, by: 5) {
                    line([(0, y + 3), (4.5, y)], 0xb8c3ce, 0.8)
                }
                line([(1, 154), (1, 164), (12, 175), (31, 175)], 0xc1f635, 1.9)
                line([(21, 172), (74, 172), (88, 175)], 0xb0e828, 1.3)
            }
        }
    }

    func huolin() {
        armor([0xffeb8b, 0xc84b12, 0xffc74e, 0xa52f0b, 0xffde80, 0xa82a0e],
              shadow: 0x6e1308, edge: 0xffda70)
        for flip in [false, true] {
            reflected(horizontal: flip) {
                for bottom in [false, true] {
                    reflected(vertical: bottom) {
                        polygon([(0, 11), (11, 0), (54, 0), (31, 5), (15, 5),
                                 (5, 17), (5, 27), (0, 45)], 0x921b10)
                        polygon([(0, 28), (0, 13), (13, 0), (31, 0), (20, 3), (23, 4),
                                 (12, 6), (6, 14), (5, 22), (3, 18)], 0xffc348)
                        line([(1, 15), (13, 1), (25, 1)], 0xfff5c1, 1.4)
                    }
                }
                line([(2, 51), (2, 122)], 0xad2120, 2.5)
                line([(1, 66), (1, 110)], 0xffdf76, 1.2)
            }
        }
        polygon([(60, 172), (88, 169), (116, 172), (88, 176)], 0xffc35a)
        polygon([(77, 172), (88, 168), (99, 172), (88, 176)], 0x70210e)
        polygon([(80, 172), (88, 169.6), (96, 172), (88, 175)], 0x57d9ff)
        line([(82, 172), (88, 170.3), (93, 172)], 0xd9ffff)
    }

    func sakura() {
        rim(outer: rounded(0), inner: rounded(4),
            stops: [0xffcfcc, 0xfff0d7, 0xda8593, 0xfff2e6, 0xea9ca1, 0xffdacd])
        stroke(rounded(0.5), 0xfffbef, 1)
        stroke(rounded(3.8), 0xb44e62, 0.7, 0.86)
        stroke(rounded(5.4), 0xfff6e7, 0.9, 0.83)
        for side in [false, true] {
            reflected(horizontal: side, vertical: !side) {
                for (x, y, r) in [(9.0, 9.0, 4.5), (18.5, 3.7, 2.8), (3.1, 18.7, 2.3)] {
                    g.saveGState()
                    g.translateBy(x: x, y: y)
                    for _ in 0..<5 {
                        g.rotate(by: .pi * 0.4)
                        let petal = CGRect(x: -r * 0.39, y: -r, width: r * 0.78, height: r)
                        g.setFillColor(color(0xfff9f2))
                        g.fillEllipse(in: petal)
                        g.setStrokeColor(color(0xe27a91))
                        g.setLineWidth(0.45)
                        g.strokeEllipse(in: petal)
                    }
                    g.setFillColor(color(0xd49a55))
                    g.fillEllipse(in: CGRect(x: -0.8, y: -0.8, width: 1.6, height: 1.6))
                    g.restoreGState()
                }
                jewel(2.1, 57, radius: 1.7, color: 0xe48091)
            }
        }
    }

    func shogun() {
        rim(outer: rounded(0), inner: rounded(4.8),
            stops: [0x4f2d87, 0xa084ef, 0x351667, 0x793acd, 0x40247b, 0xb398ed])
        stroke(rounded(0.65), 0xffdc98, 1.15)
        stroke(rounded(3.9), 0xf5d48f, 0.8)
        stroke(rounded(5), 0x2c1549, 1.25)
        for flip in [false, true] {
            reflected(horizontal: flip) {
                for bottom in [false, true] {
                    reflected(vertical: bottom) {
                        line([(1, 34), (5, 21), (4, 16), (16, 4), (21, 5), (34, 1)], 0xffdd98, 1.1)
                        jewel(8.2, 8.2, radius: 3.3, color: 0xffd37b)
                    }
                }
                polygon([(0, 73), (6, 87), (0, 102)], 0xf8d38f)
                polygon([(0, 76), (4.5, 87), (0, 98)], 0x4d287a)
                jewel(2.5, 87, radius: 1.75, color: 0xffffff)
                line([(65, 175), (76, 171), (88, 173)], 0xffd090, 1.2)
            }
        }
        jewel(88, 172, radius: 4, color: 0xffcf7c)
        jewel(88, 172, radius: 2.6, color: 0x8d50ed)
    }

    func mint() {
        rim(outer: rounded(0), inner: rounded(4.1),
            stops: [0xbafde4, 0x78cead, 0x51ae92, 0x90ebd0, 0x368e79, 0x286d66])
        stroke(rounded(0.6), 0x17483d, 1.1)
        stroke(rounded(2), 0xd3fff1, 1.3, 0.95)
        stroke(rounded(4), 0x125840, 0.65, 0.65)
        for flip in [false, true] {
            reflected(horizontal: flip) {
                let button = CGPath(roundedRect: CGRect(x: 0.5, y: 61, width: 3.7, height: 29),
                                    cornerWidth: 1.85, cornerHeight: 1.85, transform: nil)
                g.addPath(button)
                g.setFillColor(color(flip ? 0x205b52 : 0xfb7364))
                g.fillPath()
                stroke(button, 0x1f6150, 0.65)
                line([(1.55, 64), (1.55, 87)], 0xffffff, 0.75, 0.8)
            }
        }
    }

    func write(_ key: String) throws {
        let url = URL(fileURLWithPath: "Sources/ReclaudeGauge/Artwork/\(key)-frame.png")
        let bitmap = NSBitmapImageRep(cgImage: g.makeImage()!)
        let png = bitmap.representation(using: .png, properties: [:])!
        if (try? Data(contentsOf: url)) != png { try png.write(to: url, options: .atomic) }
    }
}

for (name, paint) in [("mecha", Frame.mecha), ("eva", Frame.eva), ("bujin", Frame.bujin),
                      ("huolin", Frame.huolin), ("sakura", Frame.sakura),
                      ("lavender", Frame.shogun), ("mint", Frame.mint)] {
    let frame = Frame()
    paint(frame)()
    try frame.write(name)
}
