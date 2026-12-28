import Metal

/// A marching-squares cell owns each outgoing edge and its successor's incoming
/// link. Resolve these links on device for the silhouette and crease passes.
final class MetalContours {
    private let trace, smooth, light: MTLComputePipelineState
    private let indices, geometry: MTLBuffer
    let counters, vertices: MTLBuffer
    private var links: MTLBuffer?
    static let limit = 1024

    init?(device: MTLDevice, library: MTLLibrary) {
        func pipeline(_ name: String) -> MTLComputePipelineState? {
            guard let f = library.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: f)
        }
        guard let trace = pipeline("traceEdges"), let smooth = pipeline("smoothEdges"),
            let light = pipeline("lightEdges"),
            let indices = device.makeBuffer(length: 10 * Self.limit * 4, options: .storageModePrivate),
            let counters = device.makeBuffer(length: 40, options: .storageModeShared),
            let vertices = device.makeBuffer(length: 10 * Self.limit * 32, options: .storageModeShared),
            let geometry = device.makeBuffer(length: RigWorkspace.maxEllipsoids * 48, options: .storageModeShared)
        else { return nil }
        self.trace = trace
        self.smooth = smooth
        self.light = light
        self.indices = indices
        self.counters = counters
        self.vertices = vertices
        self.geometry = geometry
    }

    func encode(_ encoder: MTLComputeCommandEncoder, ws: RigWorkspace) -> Bool {

        let w = ws.gridW
        let h = ws.gridH
        let size = w * h * 20 * 12
        if (links?.length ?? 0) < size {
            links = trace.device.makeBuffer(length: size * 3 / 2, options: .storageModePrivate)
        }
        guard let links else { return false }
        let ptr = geometry.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        for i in 0..<ws.count {
            ptr[i * 3] = SIMD4(Float(ws.cx[i]), Float(ws.cy[i]), Float(ws.cz[i]), Float(ws.approxR[i]))
            ptr[i * 3 + 1] = SIMD4(Float(ws.dzx[i]), Float(ws.dzy[i]), Float(ws.zVar[i]), Float(ws.part[i]))
            ptr[i * 3 + 2] = SIMD4(Float(ws.inv00[i]), Float(ws.inv01[i]), Float(ws.inv11[i]), Float(ws.rad2[i]))
        }
        var spans = [SIMD2<UInt32>](repeating: .zero, count: 9)
        spans[0].x = UInt32(ws.count)
        for sp in ws.spans where sp.rim != 0 {
            spans[sp.part] = SIMD2(UInt32(sp.a), UInt32(sp.b))
        }
        counters.contents().initializeMemory(as: UInt8.self, repeating: 0, count: 40)
        encoder.setBuffer(links, offset: 0, index: 8)
        encoder.setBuffer(indices, offset: 0, index: 9)
        encoder.setBuffer(counters, offset: 0, index: 10)
        encoder.setBuffer(vertices, offset: 0, index: 11)
        encoder.setBuffer(geometry, offset: 0, index: 12)
        spans.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 13) }
        encoder.setComputePipelineState(trace)
        encoder.dispatchThreads(
            MTLSize(width: w - 1, height: h - 1, depth: 10),
            threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        for stage in [smooth, light] {
            encoder.setComputePipelineState(stage)
            encoder.dispatchThreads(
                MTLSize(width: Self.limit, height: 10, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        }
        return true
    }

    static let source = """
        struct Link { uint prev, next, slot; };
        struct Ellipse { float4 center, slope, inv; };
        constant uint capacity=1024;
        inline void connect(device Link *links,device uint *ids,device atomic_uint *count,uint from,uint to){
            uint slot=atomic_fetch_add_explicit(count,1,memory_order_relaxed);
            if(slot<capacity) ids[slot]=from;
            links[from].slot=slot;
            links[from].next=to;
            links[to].prev=from;
        }
        kernel void traceEdges(device float *fields [[buffer(0)]],constant uint2 &sz [[buffer(3)]],
            device Link *links [[buffer(8)]],device uint *ids [[buffer(9)]],device atomic_uint *counts [[buffer(10)]],
            uint3 id [[thread_position_in_grid]]) {
            uint p=id.z,n=sz.x*sz.y,g=id.y*sz.x+id.x;
            device float *f=fields+((p==0||p==9)?11:p)*n+g;
            float iso=p==9?3.1f:0;
            uint code=(f[0]<iso)|((f[1]<iso)<<1)|((f[sz.x+1]<iso)<<2)|((f[sz.x]<iso)<<3);
            if(!code||code==15) return;
            uint t=2*g,r=t+3,b=t+2*sz.x,l=t+1;
            links+=p*2*n; ids+=p*capacity; counts+=p;
            switch(code){
            case 1: connect(links,ids,counts,l,t);break;
            case 2: connect(links,ids,counts,t,r);break;
            case 3: connect(links,ids,counts,l,r);break;
            case 4: connect(links,ids,counts,r,b);break;
            case 5: connect(links,ids,counts,l,t);connect(links,ids,counts,r,b);break;
            case 6: connect(links,ids,counts,t,b);break;
            case 7: connect(links,ids,counts,l,b);break;
            case 8: connect(links,ids,counts,b,l);break;
            case 9: connect(links,ids,counts,b,t);break;
            case 10: connect(links,ids,counts,t,r);connect(links,ids,counts,b,l);break;
            case 11: connect(links,ids,counts,b,r);break;
            case 12: connect(links,ids,counts,r,l);break;
            case 13: connect(links,ids,counts,r,t);break;
            case 14: connect(links,ids,counts,t,l);break;
            }
        }
        inline float2 crossing(device float *f,uint k,uint w,float iso){
            uint g=k/2;
            float a=f[g],b=f[g+(k%2?w:1)];
            float frac=abs(b-a)>1e-12f?saturate((iso-a)/(b-a)):.5f;
            return float2(g%w,g/w)+(k%2?float2(0,frac):float2(frac,0));
        }
        kernel void smoothEdges(device float *fields [[buffer(0)]],constant float4 &grid [[buffer(2)]],
            constant uint2 &sz [[buffer(3)]],device Link *links [[buffer(8)]],device uint *ids [[buffer(9)]],
            device uint *counts [[buffer(10)]],device float4 *out [[buffer(11)]],uint2 id [[thread_position_in_grid]]) {
            uint p=id.y,n=sz.x*sz.y;
            if(id.x>=counts[p]||counts[p]>capacity) return;
            links+=p*2*n;
            uint k=ids[p*capacity+id.x],a=k,b=k;
            float iso=p==9?3.1f:0;
            device float *f=fields+((p==0||p==9)?11:p)*n;
            // Repeated [1,2,1] smoothing is a single binomial convolution.
            int radius=p==9?6:(p==0?1:3);
            float weight=radius==6?924.f/4096:(radius==1?.5f:20.f/64);
            float2 pos=crossing(f,k,sz.x,iso)*weight;
            for(int d=1;d<=radius;d++){
                a=links[a].prev; b=links[b].next;
                if(a>=n*2||b>=n*2) {out[2*(p*capacity+id.x)]=float4(0,0,capacity,0);return;}
                weight*=float(radius-d+1)/float(radius+d);
                pos+=weight*(crossing(f,a,sz.x,iso)+crossing(f,b,sz.x,iso));
            }
            out[2*(p*capacity+id.x)]=float4(grid.xy+pos*grid.z,links[links[k].next].slot,links[links[k].prev].slot);
        }
        kernel void lightEdges(device float *fields [[buffer(0)]],constant float4 &grid [[buffer(2)]],
            constant uint2 &sz [[buffer(3)]],constant float4 &ears [[buffer(6)]],
            device uint *counts [[buffer(10)]],device float4 *out [[buffer(11)]],
            device Ellipse *ell [[buffer(12)]],constant uint2 *spans [[buffer(13)]],uint2 id [[thread_position_in_grid]]) {
            uint p=id.y;
            if(!p||p==9||id.x>=counts[p]||counts[p]>capacity) return;
            out+=2*p*capacity;
            float4 v=out[2*id.x];
            if(max(v.z,v.w)>=capacity) return;
            uint next=uint(out[2*uint(v.z)].z),prev=uint(out[2*uint(v.w)].w);
            if(max(prev,next)>=capacity) return;
            float2 t=out[2*next].xy-out[2*prev].xy;
            float2 normal=float2(t.y,-t.x)/max(length(t),1e-6f);
            uint2 cell=uint2(clamp(rint((v.xy-grid.xy)/grid.z),float2(0),float2(sz-1)));
            float inside=-fields[(11*sz.y+cell.y)*sz.x+cell.x];
            out[2*id.x+1]=float4(normal,0,0);
            if(inside<=.8f) return;
            float depth=0,weights=0;
            for(uint j=spans[p].x;j<=spans[p].y;j++) {
                Ellipse e=ell[j];float2 q=v.xy-e.center.xy;
                float dist=length(q)-e.center.w;
                if(dist>12) continue;
                float w=dist>0?exp(-dist/1.5f):1;
                depth+=w*(e.center.z+dot(q,e.slope.xy));weights+=w;
            }
            if(weights<1e-9f) return;
            depth/=weights;
            float bg=-1e9f;
            for(uint j=0;j<spans[0].x;j++) {
                Ellipse e=ell[j];uint part=uint(e.slope.w);
                if(part==p||(p==6&&part>=7)||(p>=7&&part==6)) continue;
                float2 q=v.xy+normal*.6f-e.center.xy;
                if(dot(q,q)>e.inv.w) continue;
                float h=1-dot(float3(q.x*q.x,2*q.x*q.y,q.y*q.y),e.inv.xyz);
                if(h>0) bg=max(bg,e.center.z+dot(q,e.slope.xy)+sqrt(h*e.slope.z));
            }
            if(bg< -1e8f||bg>=depth+.4f) return;
            float val=smoothstep(p>=7?5.f:(p==6?.8f:.6f),p>=7?14.f:(p==6?5.f:3.6f),depth-bg)*smoothstep(.8f,2.6f,inside);
            if(p>=7) val*=1-smoothstep(7.f,15.f,distance(v.xy,p==7?ears.xy:ears.zw));
            out[2*id.x+1]=float4(normal,val,0);
        }
        """
}
