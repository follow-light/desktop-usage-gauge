import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReclaudeGauge

final class RenderingTests: XCTestCase {
    @MainActor
    func testAllFacesRenderAtTheirActualSizes() throws {
        _ = NSApplication.shared
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for reading in PreviewReading.allCases {
            let store = reading.makeStore(at: now)
            for skin in Skin.allCases {
                try autoreleasepool {
                    for size in WidgetSize.allCases {
                        try render(GaugeView(store: store, skin: skin, size: size),
                                   side: size.side, label: "\(skin.title) \(reading.rawValue) \(size.title)")
                    }
                    try render(ParkedBall(store: store, skin: skin),
                               side: ParkedBall.side, label: "\(skin.title) 贴边")
                }
            }
        }
    }

    /// Exercise the composited widget. Merely packaging a transparent frame doesn't
    /// protect against accidentally dropping its overlay or masking out its edges.
    @MainActor
    func testFrameIsVisibleAndCornersAreTransparent() throws {
        _ = NSApplication.shared
        let store = PreviewReading.dual.makeStore(at: Date(timeIntervalSince1970: 1_800_000_000))
        for skin in Skin.allCases where skin.illustratedTheme {
            let frame = try XCTUnwrap(Artwork.frame(for: skin))
            for size in WidgetSize.allCases {
                let face = GaugeView(store: store, skin: skin, size: size).environment(\.snapshotMode, true)
                let renderer = ImageRenderer(content: face)
                renderer.scale = 3
                let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                let label = "\(skin.title) \(size.title)"
                XCTAssertEqual(image.colorAt(x: 0, y: 0)?.alphaComponent, 0, label)
                // Compare at the rendered scale. Downsampling changes single-pixel highlights.
                let reference = ImageRenderer(content: Image(nsImage: frame).resizable().interpolation(.high)
                    .frame(width: size.side, height: size.side))
                reference.scale = renderer.scale
                let artwork = NSBitmapImageRep(cgImage: try XCTUnwrap(reference.cgImage))
                var samples = 0
                var difference: CGFloat = 0
                for y in stride(from: image.pixelsHigh / 4, to: image.pixelsHigh * 3 / 4, by: 9) {
                    for x in [Int(6 * size.scale), image.pixelsWide - 1 - Int(6 * size.scale)] {
                        let expected = try XCTUnwrap(artwork.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        guard expected.alphaComponent > 0.98 else { continue }
                        let rim = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        XCTAssertEqual(rim.alphaComponent, 1, label)
                        difference += abs(rim.redComponent - expected.redComponent)
                        difference += abs(rim.greenComponent - expected.greenComponent)
                        difference += abs(rim.blueComponent - expected.blueComponent)
                        samples += 1
                    }
                }
                XCTAssertGreaterThan(samples, 12, label)
                XCTAssertLessThan(difference / CGFloat(max(samples * 3, 1)), 0.05, label)
            }
        }
    }

    @MainActor
    func testLongAndStaleReadingsAndMissingReset() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let relay = UsageStore(now: now, provider: .cockpit, relayChoiceID: nil, historyFile: nil)
        relay.receiveRelay(.init(choice: .init(id: "example", title: String(repeating: "长名称", count: 10)),
                                 balance: 999999.99, todayCost: nil, yesterdayCost: 0, unit: "CNY",
                                 at: now.addingTimeInterval(-1900)))
        XCTAssertFalse(relay.fresh)
        let percent = UsageStore(now: now, provider: .recodex, historyFile: nil)
        percent.receive(.init(at: now, limits: [.init(minutes: 525599, used: 1, reset: nil)], plan: nil))
        let loading = UsageStore(now: now, provider: .recodex, historyFile: nil)
        for store in [relay, percent, loading] {
            for skin in Skin.allCases {
                try render(GaugeView(store: store, skin: skin, size: .small), side: 108, label: skin.title)
            }
        }
    }

    /// Check just the live portion of each illustration, away from the headline text. This
    /// catches a static track or misplaced mask that a successful 176-point render cannot.
    @MainActor
    func testThemeMetersMoveWithTheReading() throws {
        _ = NSApplication.shared
        let regions: [Skin: CGRect] = [
            .mecha: CGRect(x: 99, y: 31, width: 45, height: 12),
            .eva: CGRect(x: 54, y: 131, width: 46, height: 8),
            .bujin: CGRect(x: 79, y: 112, width: 38, height: 6),
            .huolin: CGRect(x: 25, y: 108, width: 18, height: 10),
            .sakura: CGRect(x: 32, y: 87, width: 26, height: 8),
            .lavender: CGRect(x: 104, y: 31, width: 50, height: 13),
            .mint: CGRect(x: 117, y: 45, width: 19, height: 12)
        ]
        XCTAssertEqual(Set(regions.keys), Set(Skin.allCases.filter(\.illustratedTheme)))
        let store = PreviewReading.dual.makeStore(at: Date(timeIntervalSince1970: 1_800_000_000))
        for (skin, region) in regions {
            store.session.used = 0.22
            let face = GaugeView(store: store, skin: skin).environment(\.snapshotMode, true)
            let renderer = ImageRenderer(content: face)
            func pixels() throws -> [UInt8] {
                let image = try XCTUnwrap(renderer.cgImage)
                let crop = try XCTUnwrap(image.cropping(to: region))
                let bytes = try XCTUnwrap(CGContext(data: nil, width: crop.width, height: crop.height,
                                                    bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                                    space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                bytes.draw(crop, in: CGRect(origin: .zero, size: region.size))
                let data = try XCTUnwrap(bytes.data).assumingMemoryBound(to: UInt8.self)
                return Array(UnsafeBufferPointer(start: data, count: bytes.bytesPerRow * bytes.height))
            }
            let low = try pixels()
            // SwiftUI batches invalidations until the next main run loop pass. Require the
            // mounted view to invalidate and re-read its data, without rebuilding the face.
            let changedFrame = expectation(description: "Update " + skin.title)
            let observation = renderer.objectWillChange.prefix(1).sink { changedFrame.fulfill() }
            store.session.used = 0.72
            wait(for: [changedFrame], timeout: 1)
            observation.cancel()
            let high = try pixels()
            let changed = zip(low, high).filter { abs(Int($0) - Int($1)) > 20 }.count
            XCTAssertGreaterThan(changed, 20, skin.title)
        }
    }

    @MainActor
    private func render(_ view: some View, side: CGFloat, label: String) throws {
        let renderer = ImageRenderer(content: view.environment(\.snapshotMode, true))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage, label)
        XCTAssertEqual(image.width, Int(side * 2), label)
        XCTAssertEqual(image.height, Int(side * 2), label)
    }
}
