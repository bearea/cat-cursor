import CoreGraphics
import Foundation
import Metal
import QuartzCore

/// Reuse the grids on device from the first distance pass through presentation.
/// Keep the same 48-direction supports and blur boundaries as RigWorkspace.
final class MetalFields {
    let device: MTLDevice
    private let body: MetalBody?
    private var previous: MTLCommandBuffer?
    private let contours: MetalContours?
    private let shadow: MetalShadow?
    private let queue: MTLCommandQueue
    private let stamp, blur, merge, tips: MTLComputePipelineState
    private let segments: MTLBuffer
    private var fields: MTLBuffer?
    private var ranges = [SIMD2<UInt32>](repeating: .zero, count: 9)
    private var segmentCount = 0
    private var failed = false

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
            let queue = device.makeCommandQueue(),
            let segments = device.makeBuffer(length: 192 * 56 * 4, options: .storageModeShared)
        else { return nil }
        self.device = device
        self.queue = queue
        self.segments = segments
        do {
            let options = MTLCompileOptions()
            options.fastMathEnabled = false
            let library = try device.makeLibrary(
                source: Self.source + "\n" + MetalShadow.source + "\n" + MetalContours.source + "\n"
                    + MetalBody.source, options: options)
            func pipeline(_ name: String) throws -> MTLComputePipelineState {
                guard let fn = library.makeFunction(name: name) else { throw CocoaError(.fileReadCorruptFile) }
                return try device.makeComputePipelineState(function: fn)
            }
            body = MetalBody(device: device, library: library)
            contours = MetalContours(device: device, library: library)
            shadow = MetalShadow(device: device, library: library)
            stamp = try pipeline("stamp")
            blur = try pipeline("blur")
            merge = try pipeline("mergeFields")
            tips = try pipeline("restoreTips")
        } catch {
            NSLog("CatCursor Metal unavailable: %@", String(describing: error))
            return nil
        }
    }

    private func append(
        _ ws: RigWorkspace, _ a: Int, _ b: Int,
        smooth: Float = 0, shrink: Double = 0
    ) {
        guard segmentCount < 192 else {
            failed = true
            return
        }
        let out = segments.contents().assumingMemoryBound(to: Float.self) + segmentCount * 56
        let r1 = max(ws.cxx[a], ws.cyy[a]) + abs(ws.cxy[a])
        let r2 = max(ws.cxx[b], ws.cyy[b]) + abs(ws.cxy[b])
        out[0] = Float((ws.cx[a] + ws.cx[b]) * 0.5)
        out[1] = Float((ws.cy[a] + ws.cy[b]) * 0.5)
        out[2] = Float(sqrt(max(r1, r2)) + hypot(ws.cx[a] - ws.cx[b], ws.cy[a] - ws.cy[b]) * 0.5 - shrink)
        out[3] = smooth
        for i in stride(from: 0, to: 48, by: 2) {
            out[8 + i] = Float(max(ws.supD[a * 48 + i], ws.supD[b * 48 + i]) - shrink)
        }
        out[4] = floor((-out[32] - 7 - Float(ws.gridX0)) / Float(ws.gridStep))
        out[5] = floor((-out[44] - 7 - Float(ws.gridY0)) / Float(ws.gridStep))
        out[6] = ceil((out[8] + 7 - Float(ws.gridX0)) / Float(ws.gridStep))
        out[7] = ceil((out[20] + 7 - Float(ws.gridY0)) / Float(ws.gridStep))
        segmentCount += 1
    }

    func evaluate(_ ws: RigWorkspace, rig: SolvedCatRig, pose: CatPose, crouch: Double, frame: MetalFrame) -> Bool {
        guard !failed, ws.gridStep == 1.25, let contours, let shadow, let body else { return false }
        if let previous {
            if previous.status != .completed { previous.waitUntilCompleted() }
            if previous.status == .error {
                failed = true
                return false
            }
        }
        guard body.prepare(frame, ws: ws, rig: rig, pose: pose) else { return false }
        let w = ws.gridW
        let h = ws.gridH
        let n = w * h
        let bytes = 15 * n * 4
        if (fields?.length ?? 0) < bytes {
            fields = device.makeBuffer(length: bytes * 3 / 2, options: .storageModePrivate)
        }
        guard let fields, let command = queue.makeCommandBuffer(),
            let encoder = command.makeComputeCommandEncoder()
        else { return false }
        segmentCount = 0
        var bounds = [SIMD4<Int32>]()
        for part in 0..<9 {
            let start = segmentCount
            for sp in ws.spans where sp.part == part {
                let end = max(sp.a + 1, sp.b)
                for j in sp.a..<end {
                    let paw = (1...4).contains(part) && j == end - 1
                    append(ws, j, min(j + 1, sp.b), smooth: paw ? 2.5 : 0)
                }
            }
            if part == 0 && crouch > 0.02 {
                let feet = ws.spans.filter { $0.rim == 1 && $0.part != 5 }.map { $0.b }
                func lift(_ i: Int) -> Double { max(0, ws.wy[i] - pose.root.y - 5) }
                for (q, foot) in feet.enumerated() {
                    for other in feet.dropFirst(q + 1) {
                        append(ws, foot, other, shrink: 14 * (1 - crouch) + 1.2 * max(lift(foot), lift(other)))
                    }
                    if q < 2 && rig.up > 0.05 {
                        append(ws, ws.chestAt, foot, shrink: 14 * (1 - crouch * rig.up) + 1.2 * lift(foot))
                    }
                }
            }
            ranges[part] = SIMD2(UInt32(start), UInt32(segmentCount))
            if (1...4).contains(part) {
                let b = ws.partBounds(partId: part)
                bounds.append(SIMD4(Int32(b.0), Int32(b.1), Int32(b.2), Int32(b.3)))
            }
        }
        guard !failed else {
            encoder.endEncoding()
            return false
        }
        let left = CatRigSolver.projectRigYDown(rig.earL.tip)
        let right = CatRigSolver.projectRigYDown(rig.earR.tip)
        var grid = SIMD4<Float>(
            Float(ws.gridX0), Float(ws.gridY0), Float(ws.gridStep), Float(0.5 + 4.5 * (1 - crouch)))
        var ears = SIMD4<Float>(Float(left.x), Float(left.y), Float(right.x), Float(right.y))
        var size = SIMD2<UInt32>(UInt32(w), UInt32(h))
        encoder.setBuffer(fields, offset: 0, index: 0)
        encoder.setBuffer(segments, offset: 0, index: 1)
        encoder.setBytes(&grid, length: 16, index: 2)
        encoder.setBytes(&size, length: 8, index: 3)
        ranges.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 4) }
        bounds.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 5) }
        encoder.setBytes(&ears, length: 16, index: 6)
        func dispatch(_ pipeline: MTLComputePipelineState, _ depth: Int = 1) {
            encoder.setComputePipelineState(pipeline)
            encoder.dispatchThreads(
                MTLSize(width: w, height: h, depth: depth),
                threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        }
        func filter(_ src: UInt32, _ dst: UInt32, _ depth: Int = 1) {
            var indices = SIMD2(src, dst)
            encoder.setBytes(&indices, length: 8, index: 7)
            dispatch(blur, depth)
        }
        dispatch(stamp, 9)
        filter(1, 11, 4)
        filter(11, 1, 4)
        dispatch(merge)
        for _ in 0..<2 {
            filter(9, 11)
            filter(11, 9)
        }
        dispatch(tips)
        filter(9, 11)
        guard contours.encode(encoder, ws: ws) else {
            encoder.endEncoding()
            return false
        }
        body.encodeRim(encoder)
        encoder.endEncoding()
        guard shadow.encode(command, ws, pose: pose, frame: frame, body: body, contours: contours) else {
            return false
        }
        if let drawable = frame.drawable { command.present(drawable) }
        command.commit()
        previous = command
        if frame.drawable == nil {
            command.waitUntilCompleted()
            return command.status == .completed
        }
        return true
    }

    private static let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Segment { float4 bound, box; float d[48]; };
        inline float value(device const Segment &s, float2 p, int k) {
            float c;
            float r = sincos(k * (M_PI_F/24.f),c);
            return dot(p,float2(c,r)) - s.d[k];
        }
        kernel void stamp(device float *f [[buffer(0)]], device const Segment *segs [[buffer(1)]],
                          constant float4 &grid [[buffer(2)]], constant uint2 &sz [[buffer(3)]],
                          constant uint2 *ranges [[buffer(4)]], uint3 id [[thread_position_in_grid]]) {
            float2 uv = float2(id.xy), p = grid.xy + uv*grid.z;
            float cur=30;
            uint2 range=ranges[id.z];
            for(uint j=range.x;j<range.y && cur>=-7;j++){
                device const Segment &s=segs[j];
                if(any(uv<s.box.xy)||any(uv>s.box.zw)) continue;
                float k=s.bound.w, cutoff=min(cur+k,7.f), limit=s.bound.z+cutoff;
                float2 delta=p-s.bound.xy;
                if(limit<0 || dot(delta,delta)>limit*limit) continue;
                float best=p.x-s.d[0]; int idx=0;
                float a=(p.x+p.y)*0.70710678118f,b=(p.y-p.x)*0.70710678118f;
                float v[8]={p.x,a,p.y,b,-p.x,-a,-p.y,-b};
                for(int i=1;i<8;i++){
                    float t=v[i]-s.d[6*i];
                    if(t>best){best=t;idx=6*i;}
                }
                if(best>cutoff) continue;
                float right=value(s,p,(idx+2)%48),left=value(s,p,(idx+46)%48);
                if(right>best) {
                    while(right>best){left=best;best=right;idx=(idx+2)%48;right=value(s,p,(idx+2)%48);}
                } else {
                    while(left>best){right=best;best=left;idx=(idx+46)%48;left=value(s,p,(idx+46)%48);}
                }
                float curve=2*best-left-right;
                if(curve>1e-6f) best+=(right-left)*(right-left)/(8*curve);
                float h=k>0?max(k-abs(best-cur),0.f)/k:0;
                cur=min(best,cur)-h*h*k*.25f;
            }
            f[(id.z*sz.y+id.y)*sz.x+id.x]=cur;
        }
        inline float row(device float *f,int t,bool edge) {
            return edge?f[t]:(f[t-1]+2*f[t]+f[t+1])*.25f;
        }
        kernel void blur(device float *f [[buffer(0)]],constant uint2 &sz [[buffer(3)]],
                         constant int4 *bounds [[buffer(5)]],constant uint2 &slots [[buffer(7)]],
                         uint3 id [[thread_position_in_grid]],uint3 extent [[threads_per_grid]]) {
            int w=sz.x, n=w*sz.y, t=id.y*w+id.x;
            int4 b=extent.z==4?bounds[id.z]:int4(0,0,w-1,sz.y-1);
            device float *src=f+(slots.x+id.z)*n;
            bool edge=id.x==b.x||id.x==b.z;
            float out=src[t];
            if(id.x>=b.x&&id.x<=b.z&&id.y>b.y&&id.y<b.w)
                out=(row(src,t-w,edge)+2*row(src,t,edge)+row(src,t+w,edge))*.25f;
            f[(slots.y+id.z)*n+t]=out;
        }
        inline float blendMin(float a,float b,float k) {
            float h=max(k-abs(a-b),0.f);
            return min(a,b)-h*h/k*.25f;
        }
        kernel void mergeFields(device float *f [[buffer(0)]],constant float4 &g [[buffer(2)]],
                                constant uint2 &sz [[buffer(3)]],uint2 id [[thread_position_in_grid]]) {
            int n=sz.x*sz.y;
            f+=id.y*sz.x+id.x;
            float m=blendMin(f[0],f[6*n],4);
            for(int j=1;j<=4;j++) m=min(m,blendMin(f[0],f[j*n],g.w));
            f[9*n]=f[10*n]=min(m,blendMin(f[6*n],min(f[7*n],f[8*n]),2));
        }
        kernel void restoreTips(device float *f [[buffer(0)]],constant float4 &g [[buffer(2)]],
                                constant uint2 &sz [[buffer(3)]],constant float4 &ears [[buffer(6)]],
                                uint2 id [[thread_position_in_grid]]) {
            float2 p=g.xy+float2(id)*g.z;
            float d=min(distance(p,ears.xy),distance(p,ears.zw));
            int n=sz.x*sz.y;
            f+=id.y*sz.x+id.x;
            float m=d<12?mix(f[10*n],f[9*n],smoothstep(4.f,12.f,d)):f[9*n];
            f[9*n]=blendMin(m,f[5*n],5);
        }
        """
}
