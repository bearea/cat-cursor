import CoreGraphics
import Metal

/// GPU-only path for solid coats. Use the nonzero winding rule for the two
/// curved silhouettes, then composite the same vector face and lit creases.
final class MetalBody {
    private let fan, cover, crease, decal: MTLRenderPipelineState
    private let wind, fill, plain: MTLDepthStencilState
    private var face: MTLTexture?
    private var faceStorage: MTLBuffer?
    private var bitmap: CGContext?
    private let filter: MTLComputePipelineState

    init?(device: MTLDevice, library: MTLLibrary) {
        func state(_ vertex: String, fragment: String = "bodyColor", mask: Bool = false) -> MTLRenderPipelineState?
        {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.depthAttachmentPixelFormat = .depth32Float_stencil8
            d.stencilAttachmentPixelFormat = .depth32Float_stencil8
            d.rasterSampleCount = 4
            let c = d.colorAttachments[0]!
            c.pixelFormat = .bgra8Unorm
            if mask { c.writeMask = [] }
            if fragment == "faceColor" {
                c.isBlendingEnabled = true
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        let winding = MTLDepthStencilDescriptor()
        let front = MTLStencilDescriptor()
        let back = MTLStencilDescriptor()
        front.depthStencilPassOperation = .incrementWrap
        back.depthStencilPassOperation = .decrementWrap
        winding.frontFaceStencil = front
        winding.backFaceStencil = back
        let test = MTLDepthStencilDescriptor()
        let s = MTLStencilDescriptor()
        s.stencilCompareFunction = .notEqual
        s.depthStencilPassOperation = .zero
        test.frontFaceStencil = s
        test.backFaceStencil = s
        guard let fan = state("curveFan", mask: true), let cover = state("coverQuad"),
            let crease = state("rimStrip"), let decal = state("coverQuad", fragment: "faceColor"),
            let wind = device.makeDepthStencilState(descriptor: winding),
            let fill = device.makeDepthStencilState(descriptor: test),
            let plain = device.makeDepthStencilState(descriptor: MTLDepthStencilDescriptor()),
            let fn = library.makeFunction(name: "finishRim"),
            let filter = try? device.makeComputePipelineState(function: fn)
        else { return nil }
        self.fan = fan
        self.cover = cover
        self.crease = crease
        self.decal = decal
        self.wind = wind
        self.fill = fill
        self.plain = plain
        self.filter = filter
    }

    func encodeRim(_ encoder: MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(filter)
        for i in 0...6 {
            var step = UInt32(i)
            encoder.setBytes(&step, length: 4, index: 14)
            encoder.dispatchThreads(
                MTLSize(width: MetalContours.limit, height: 8, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        }
    }

    func prepare(_ frame: MetalFrame, ws: RigWorkspace, rig: SolvedCatRig, pose: CatPose) -> Bool {
        let w = frame.target.width
        if face?.width != w {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: w, height: w, mipmapped: false)
            desc.usage = .shaderRead
            desc.storageMode = .shared
            // Core Graphics writes straight to unified memory. Keep the backing
            // allocation alive for both views until the preceding frame completes.
            let alignment = max(64, fan.device.minimumLinearTextureAlignment(for: .rgba8Unorm))
            let rowBytes = ((w * 4 + alignment - 1) / alignment) * alignment
            guard let storage = fan.device.makeBuffer(length: rowBytes * w, options: .storageModeShared),
                let texture = storage.makeTexture(descriptor: desc, offset: 0, bytesPerRow: rowBytes),
                let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: storage.contents(), width: w, height: w, bitsPerComponent: 8, bytesPerRow: rowBytes,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            bitmap = context
            face = texture
            faceStorage = storage
        }
        guard let bitmap else { return false }
        bitmap.clear(CGRect(x: 0, y: 0, width: w, height: w))
        bitmap.saveGState()
        bitmap.translateBy(x: Double(w) * 0.5, y: Double(w) * 0.5 - frame.offset)
        bitmap.scaleBy(x: frame.density, y: -frame.density)
        CatRenderer.drawFace(
            in: bitmap, ws: ws, rig: rig, pose: pose, palette: frame.palette, effScale: frame.density, hi: false)
        bitmap.restoreGState()
        bitmap.flush()
        return true
    }

    func draw(_ encoder: MTLRenderCommandEncoder, _ frame: MetalFrame, contours: MetalContours) {
        let scale = Float(2 * frame.density / Double(frame.target.width))
        var transform = SIMD4(
            scale, -scale, Float(-2 * frame.offset / Double(frame.target.width)),
            Float(max(0.85, 1 / frame.density)))
        encoder.setVertexBuffer(contours.vertices, offset: 0, index: 0)
        encoder.setVertexBuffer(contours.counters, offset: 0, index: 1)
        encoder.setVertexBytes(&transform, length: 16, index: 2)
        func color(_ c: CGColor) {
            let values = c.components!
            var rgb = SIMD4(Float(values[0]), Float(values[1]), Float(values[2]), Float(1))
            encoder.setFragmentBytes(&rgb, length: 16, index: 0)
        }
        for p: UInt32 in [9, 0] {
            var part = p
            color(p == 9 ? frame.palette.sticker : frame.palette.fur)
            encoder.setVertexBytes(&part, length: 4, index: 3)
            encoder.setDepthStencilState(wind)
            encoder.setRenderPipelineState(fan)
            encoder.drawPrimitives(
                type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: MetalContours.limit)
            encoder.setDepthStencilState(fill)
            encoder.setRenderPipelineState(cover)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.setDepthStencilState(plain)
        encoder.setRenderPipelineState(decal)
        encoder.setFragmentTexture(face, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setRenderPipelineState(crease)
        color(frame.palette.rim)
        encoder.drawPrimitives(
            type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: 8 * MetalContours.limit)
    }

    static let source = """
        kernel void finishRim(device uint *counts [[buffer(10)]],device float4 *out [[buffer(11)]],
                              constant uint &step [[buffer(14)]],uint2 id [[thread_position_in_grid]]) {
            uint p=id.y+1,n=counts[p];
            if(id.x>=n||n>capacity) return;
            out+=2*p*capacity;
            uint i=id.x;
            if(step==6) {
                if(out[2*i+1].z<=.04f){out[2*i+1].w=0;return;}
                float peak=0,len=0;
                uint k=i;
                for(uint j=0;j<n;j++){
                    if(out[2*k+1].z<=.04f) break;
                    uint next=uint(out[2*k].z);
                    len+=distance(out[2*k].xy,out[2*next].xy);
                    peak=max(peak,out[2*k+1].z);
                    k=next;
                    if(len>9&&peak>.45f) break;
                }
                k=uint(out[2*i].w);
                for(uint j=0;j<n && (len<=9||peak<=.45f);j++){
                    if(out[2*k+1].z<=.04f || k==i) break;
                    len+=distance(out[2*k].xy,out[2*uint(out[2*k].z)].xy);
                    peak=max(peak,out[2*k+1].z);
                    k=uint(out[2*k].w);
                }
                out[2*i+1].w=(len>9&&peak>.45f)?out[2*i+1].z:0.f;
                return;
            }
            uint k=uint(out[2*uint(out[2*i].w)].w);
            float val=(step==1||step==2)?1.f:0.f;
            for(int j=0;j<5;j++){
                float w=out[2*k+1][2+(step%2)];
                val=step>=4?val+.2f*w:((step==1||step==2)?min(val,w):max(val,w));
                k=uint(out[2*k].z);
            }
            out[2*i+1][3-(step%2)]=val;
        }
        vertex float4 curveFan(uint v [[vertex_id]],uint i [[instance_id]],
              device float4 *out [[buffer(0)]], device uint *counts [[buffer(1)]],
              constant float4 &tr [[buffer(2)]],constant uint &p [[buffer(3)]]) {
            if(counts[p]>capacity||i>=counts[p]||v%3==0) return float4(0,0,0,1);
            out+=2*p*capacity;
            float4 pt=out[2*i];
            float2 a=(out[2*uint(pt.w)].xy+pt.xy)*.5f,b=(out[2*uint(pt.z)].xy+pt.xy)*.5f;
            float2 pos=v==1?a:(v==5?b:(a+b)*.25f+pt.xy*.5f);
            return float4(pos*tr.xy+float2(0,tr.z),0,1);
        }
        vertex float4 rimStrip(uint v [[vertex_id]],uint i [[instance_id]],
              device float4 *out [[buffer(0)]],device uint *counts [[buffer(1)]],constant float4 &tr [[buffer(2)]]) {
            uint p=1+i/capacity,j=i%capacity;
            if(counts[p]>capacity||j>=counts[p]) return float4(0,0,0,1);
            out+=2*p*capacity;
            uint k=uint(out[2*j].z);
            if(out[2*j+1].w<=0 || out[2*k+1].w<=0) return float4(0,0,0,1);
            uint u=(v==0||v==3||v==5)?j:k;
            float2 pos=out[2*u].xy;
            if(v==2||v>=4) pos-=out[2*u+1].xy*out[2*u+1].w*tr.w;
            return float4(pos*tr.xy+float2(0,tr.z),0,1);
        }
        vertex float4 coverQuad(uint id [[vertex_id]]){
            return float4(id==1?3.f:-1.f,id==2?3.f:-1.f,0,1);
        }
        fragment float4 bodyColor(constant float4 &color [[buffer(0)]]) { return color; }
        fragment float4 faceColor(float4 p [[position]],texture2d<float,access::read> face [[texture(0)]]) {
            return face.read(uint2(p.xy));
        }
        """
}
