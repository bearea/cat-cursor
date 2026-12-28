import CoreGraphics
import Foundation
import Metal

/// Project each of the original twelve-point hulls in the vertex stage. Depth
/// suppresses overlapping hulls within a layer, so the shadow is blended once
/// per layer, exactly as with a nonzero winding fill.
final class MetalShadow {
    private let pipeline: MTLRenderPipelineState
    private let test: MTLDepthStencilState
    private let shapes: MTLBuffer
    private var color, depth: MTLTexture?
    private let pass = MTLRenderPassDescriptor()

    init?(device: MTLDevice, library: MTLLibrary) {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "projectShadow")
        desc.fragmentFunction = library.makeFunction(name: "fillShadow")
        desc.rasterSampleCount = 4
        desc.depthAttachmentPixelFormat = .depth32Float_stencil8
        desc.stencilAttachmentPixelFormat = .depth32Float_stencil8
        let c = desc.colorAttachments[0]!
        c.pixelFormat = .bgra8Unorm
        c.isBlendingEnabled = true
        c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .greater
        d.isDepthWriteEnabled = true
        guard device.supportsTextureSampleCount(4),
            let pipeline = try? device.makeRenderPipelineState(descriptor: desc),
            let test = device.makeDepthStencilState(descriptor: d),
            let shapes = device.makeBuffer(length: RigWorkspace.maxEllipsoids * 32, options: .storageModeShared)
        else { return nil }
        self.shapes = shapes
        self.pipeline = pipeline
        self.test = test
    }

    private func configure(width: Int, height: Int) -> Bool {
        if color?.width == width && color?.height == height { return true }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = .renderTarget
        desc.textureType = .type2DMultisample
        desc.sampleCount = 4
        desc.storageMode = .memoryless
        guard let color = pipeline.device.makeTexture(descriptor: desc) else { return false }
        desc.pixelFormat = .depth32Float_stencil8
        guard let depth = pipeline.device.makeTexture(descriptor: desc) else { return false }
        self.color = color
        self.depth = depth
        let attachment = pass.colorAttachments[0]!
        attachment.texture = color
        attachment.loadAction = .clear
        attachment.clearColor = MTLClearColorMake(0, 0, 0, 0)
        attachment.storeAction = .multisampleResolve
        pass.stencilAttachment.texture = depth
        pass.stencilAttachment.loadAction = .clear
        pass.stencilAttachment.storeAction = .dontCare
        pass.depthAttachment.texture = depth
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        return true
    }

    func encode(
        _ command: MTLCommandBuffer, _ ws: RigWorkspace, pose: CatPose, frame: MetalFrame, body: MetalBody,
        contours: MetalContours
    ) -> Bool {
        let alpha = min(1, max(0, pose.shadow.alpha)) * 0.16
        let density = frame.density
        let w = frame.target.width
        let h = frame.target.height
        guard configure(width: w, height: h) else { return false }
        pass.colorAttachments[0].resolveTexture = frame.target
        defer { pass.colorAttachments[0].resolveTexture = nil }
        guard
            let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { return false }
        let ptr = shapes.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        for i in 0..<ws.count {
            ptr[i * 2] = SIMD4(Float(ws.shX[i]), Float(ws.shZ[i]), Float(ws.wy[i]), Float(ws.shMinR[i]))
            ptr[i * 2 + 1] = SIMD4(Float(ws.shXX[i]), Float(ws.shXZ[i]), Float(ws.shZZ[i]), 0)
        }
        var pairs = [SIMD2<UInt32>]()
        pairs.reserveCapacity(64)
        for sp in ws.spans {
            let step = sp.part >= 7 ? max(1, sp.b - sp.a) : (sp.part == 5 ? 2 : 1)
            for t in stride(from: sp.a, to: max(sp.b, sp.a + 1), by: step) {
                pairs.append(SIMD2(UInt32(t), UInt32(min(t + step, sp.b))))
            }
        }
        var params = SIMD4(Float(pose.root.x), Float(pose.root.z), Float(pose.shadow.scale), Float(pairs.count))
        var transform = SIMD4(
            Float(2 * density / Double(w)), Float(-2 * density * CatRigSpec.sinElev / Double(h)),
            Float(1 - pow(1 - alpha, 0.125)), Float(-2 * frame.offset / Double(h)))
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(test)
        encoder.setVertexBuffer(shapes, offset: 0, index: 0)
        pairs.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
        encoder.setVertexBytes(&params, length: 16, index: 2)
        encoder.setVertexBytes(&transform, length: 16, index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 30, instanceCount: pairs.count * 8)
        body.draw(encoder, frame, contours: contours)
        encoder.endEncoding()
        return true
    }

    static let source = """
        struct Shape { float4 center, covariance; };
        struct Hit { float4 position [[position]]; float alpha; };
        inline float3 project(Shape s, float2 dir, float4 p, float spread) {
            float2 c=p.xy+(s.center.xy-p.xy)*p.z;
            float2 t=float2(dot(s.covariance.xy,dir),dot(s.covariance.yz,dir))*p.z*p.z;
            float m=sqrt(max(1e-12f,dot(t,dir)));
            float d=max(spread*(.55f+max(0.f,s.center.z)/38),-.95f*m);
            return float3(c+t/m+dir*d,dot(c,dir)+m+d);
        }
        vertex Hit projectShadow(uint v [[vertex_id]],uint id [[instance_id]],
                       device const Shape *shapes [[buffer(0)]],constant uint2 *pairs [[buffer(1)]],
                       constant float4 &p [[buffer(2)]],constant float4 &transform [[buffer(3)]]) {
            uint layer=id/uint(p.w);
            uint2 pair=pairs[id%uint(p.w)];
            Shape a=shapes[pair.x],b=shapes[pair.y];
            float spread=-4.5f+9.f*layer/7.f;
            float angle=(v%3==0?0:v/3+v%3)*(M_PI_F/6.f);
            float2 dir=float2(cos(angle),sin(angle));
            float3 u=project(a,dir,p,spread),w=project(b,dir,p,spread);
            float2 pos=(u.z>=w.z?u.xy:w.xy)*transform.xy;
            if(spread*(.55f+max(0.f,a.center.z)/38)<-a.center.w &&
               spread*(.55f+max(0.f,b.center.z)/38)<-b.center.w) pos=float2(0);
            return Hit{float4(pos+float2(0,transform.w),(layer+1)*.1f,1),transform.z};
        }
        fragment float4 fillShadow(Hit h [[stage_in]]) {return float4(0,0,0,h.alpha);}
        """
}
