import Metal
import QuartzCore

struct MetalFrame {
    let target: MTLTexture
    let drawable: CAMetalDrawable?
    let palette: CatPalette
    let density: Double
    let offset: Double
}

public final class MetalCat {
    private let ws = RigWorkspace()
    private let fields: MetalFields
    public var device: MTLDevice { fields.device }

    public init?() {
        guard let fields = MetalFields() else { return nil }
        self.fields = fields
    }

    /// Other coats need projected markings. Preserve the original renderer for
    /// those, extra-dense grids and layered cartoon effects.
    public static func supports(pose: CatPose, coat: CatCoat, ppu: Double, backing: Double) -> Bool {
        let fx = pose.fx
        return (coat == .black || coat == .white) && CatProjection.rigScale(for: ppu) * backing <= 2.56
            && fx.zzz <= 0.01 && fx.hearts <= 0.01 && fx.stars <= 0.01 && fx.impactL <= 0.01 && fx.impactR <= 0.01
            && fx.purr <= 0.01 && fx.meow <= 0.01
    }

    public func draw(
        pose raw: CatPose, yaw: Double, ppu: Double, backing: Double, coat: CatCoat, target: MTLTexture,
        drawable: CAMetalDrawable? = nil
    ) -> Bool {
        guard Self.supports(pose: raw, coat: coat, ppu: ppu, backing: backing), target.width == target.height,
            target.pixelFormat == .bgra8Unorm
        else { return false }
        let density = CatProjection.rigScale(for: ppu) * backing
        var pose = raw
        pose.root.yaw += yaw
        let rig = CatRigSolver.solve(pose)
        ws.buildEllipsoids(rig: rig, pose: pose, hi: false)
        ws.projectSupports(dirStep: 2)
        ws.ensureGrid(scale: density)
        func smooth(_ low: Double, _ high: Double, _ x: Double) -> Double {
            let f = min(1, max(0, (x - low) / (high - low)))
            return f * f * (3 - 2 * f)
        }
        let crouch = (1 - smooth(17, 24, rig.pelvis.y - pose.root.y)) * (1 - smooth(0.2, 0.6, abs(pose.root.roll)))
        let frame = MetalFrame(
            target: target, drawable: drawable, palette: CatPalette.palette(for: coat),
            density: density, offset: ppu * backing * CatProjection.renderAnchorYFactor)
        return fields.evaluate(ws, rig: rig, pose: pose, crouch: crouch, frame: frame)
    }
}
