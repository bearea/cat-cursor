import CoreGraphics
import Metal
import XCTest

@testable import CatCursorCore

final class MetalCatTests: XCTestCase {
    func testFallbackForMarkingsAndDenseGrids() {
        let pose = CatAnimations.evaluate(clip: .walk, progress: 0.25)
        for coat in [CatCoat.orange, .tuxedo, .gray] {
            XCTAssertFalse(MetalCat.supports(pose: pose, coat: coat, ppu: 46, backing: 2))
        }
        XCTAssertFalse(MetalCat.supports(pose: pose, coat: .black, ppu: 100, backing: 2))
    }

    func testMetalMatchesReferenceAcrossMotionAndScale() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
            device.supportsTextureSampleCount(4)
        else { throw XCTSkip("Requires unified memory and 4x MSAA") }
        let renderer = try XCTUnwrap(MetalCat())
        let side = 390
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .shared
        let texture = try XCTUnwrap(renderer.device.makeTexture(descriptor: desc))
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: 2, y: 2)
        let rect = CGRect(x: 0, y: 0, width: side / 2, height: side / 2)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for (i, clip) in [CatClip.run, .sit, .walk, .idle, .run, .walk].enumerated() {
            let yaw = Double(i) * 1.15
            let ppu = i % 2 == 0 ? 34.5 : 46.0
            let coat: CatCoat = i % 2 == 0 ? .black : .white
            let pose = CatAnimations.evaluate(clip: clip, progress: 0.32, yaw: yaw)
            XCTAssertTrue(renderer.draw(pose: pose, yaw: yaw, ppu: ppu, backing: 2, coat: coat, target: texture))
            texture.getBytes(
                &pixels, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
            context.clear(rect)
            CatRenderer.draw(
                in: context, rect: rect, pose: pose, yaw: yaw, pixelsPerUnit: ppu, options: .init(coat: coat))
            context.flush()
            let reference = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            var visible = 0
            var error = 0
            for j in stride(from: 0, to: pixels.count, by: 4) where pixels[j + 3] != 0 || reference[j + 3] != 0 {
                visible += 1
                var largest = 0
                for channel in 0...3 {
                    let src = channel == 3 ? 3 : 2 - channel
                    largest = max(largest, abs(Int(reference[j + channel]) - Int(pixels[j + src])))
                }
                error += largest
            }
            XCTAssertGreaterThan(visible, 1000)
            // Rasterization differs on antialiased boundaries, especially the translucent shadow.
            XCTAssertLessThan(Double(error) / Double(max(1, visible)), 5, clip.rawValue)
        }
    }
}
