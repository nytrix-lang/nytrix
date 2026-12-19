#version 460
#extension GL_EXT_mesh_shader : require

// Optional second-pass task shader: same-command-buffer D32 readback was
// populated by the opaque prepass, before the main material render pass.
// Every mip stores MAX(depth) for a 2x2 source footprint. Normal Vulkan D32
// uses 0 near and 1 far, so uncovered depth=1 must veto the rejection.
// Larger candidates scan their covering max-depth mip cells. Everything
// uncertain still emits its mesh task; no average-depth approximation.
layout(local_size_x=32) in;
layout(set=2,binding=0,std430) readonly buffer MeshWords { uint words[]; } data;
layout(set=2,binding=1,std430) readonly buffer VertexWords { uint words[]; } vertexData;
layout(set=3,binding=0,std430) buffer CurrentDepth { uint words[]; } depth;
layout(push_constant) uniform PC { mat4 vp; mat4 model; } pc;
taskPayloadSharedEXT uint meshletIDs[32];

vec3 point(uint base) {
    return vec3(uintBitsToFloat(data.words[base]),
                uintBitsToFloat(data.words[base+1u]),
                uintBitsToFloat(data.words[base+2u]));
}

// HIZ_VISIBILITY_BEGIN
#ifdef HIZ_CONE_BACKFACE
vec3 meshPoint(uint vertexID) {
    uint base=data.words[3]+vertexID*16u;
    return uintBitsToFloat(uvec3(vertexData.words[base],vertexData.words[base+1u],vertexData.words[base+2u]));
}

bool provenConeBackface(uint record,vec3 lo,vec3 hi) {
    // The local-space normal cone is bounded by the first nondegenerate
    // triangle's axis and the smallest dot with every other face normal.
    // If the cone straddles the viewing hemisphere, retain every triangle.
    uint vo=data.words[record], to=data.words[record+1u];
    uint vc=data.words[record+2u], tc=data.words[record+3u];
    if (tc==0u || tc>128u || vc<3u || vc>256u) return false;
    // Avoid unstable cone certificates from extreme coordinate ranges.
    if (any(greaterThan(abs(lo),vec3(1e6))) ||
        any(greaterThan(abs(hi),vec3(1e6)))) return false;
    vec3 axis=vec3(0.0);
    float cutoff=1.0;
    for (uint i=0u;i<tc;++i) {
        uint packed=data.words[data.words[2]+to+i];
        uint a=packed&255u,b=(packed>>8u)&255u,c=(packed>>16u)&255u;
        if (a>=vc || b>=vc || c>=vc) return false;
        vec3 p0=meshPoint(data.words[data.words[1]+vo+a]);
        vec3 p1=meshPoint(data.words[data.words[1]+vo+b]);
        vec3 p2=meshPoint(data.words[data.words[1]+vo+c]);
        vec3 normal=cross(p1-p0,p2-p0);
        float len=length(normal);
        if (!(len>1e-12) || isnan(len) || isinf(len)) return false;
        normal/=len;
        if (i==0u) axis=normal;
        float aligned=dot(axis,normal);
        if (isnan(aligned) || aligned<0.05) return false;
        cutoff=min(cutoff,clamp(aligned,-1.0,1.0));
    }
    float sine=sqrt(max(0.0,1.0-cutoff*cutoff));

    // For homogeneous projected triangle [X,Y,W], oriented area has the
    // sign of cross(edge1,edge2)·F(p). F(p) is affine in local position p:
    // X*(gradY×gradW) + Y*(gradW×gradX) + W*(gradX×gradY).
    // Requiring the cone's whole hemisphere to face backward at EVERY AABB
    // corner proves it at all triangle vertices (even under perspective,
    // orthographic projection and mirrored affine models). The viewport uses
    // negative height and VkFrontFace=COUNTER_CLOCKWISE; native raster
    // orientation verifies NEGATIVE NDC area is back-facing here.
    mat4 m=pc.vp*pc.model;
    for (int i=0;i<4;++i) {
        if (any(isnan(m[i])) || any(isinf(m[i])) ||
            any(greaterThan(abs(m[i]),vec4(1e6)))) return false;
    }
    vec3 gx=vec3(m[0][0],m[1][0],m[2][0]);
    vec3 gy=vec3(m[0][1],m[1][1],m[2][1]);
    vec3 gw=vec3(m[0][3],m[1][3],m[2][3]);
    vec3 cyw=cross(gy,gw),cwx=cross(gw,gx),cxy=cross(gx,gy);
    for (uint corner=0u;corner<8u;++corner) {
        vec3 p=vec3((corner&1u)!=0u ? hi.x : lo.x,
                    (corner&2u)!=0u ? hi.y : lo.y,
                    (corner&4u)!=0u ? hi.z : lo.z);
        vec4 c=m*vec4(p,1.0);
        vec3 field=c.x*cyw+c.y*cwx+c.w*cxy;
        float len=length(field);
        if (!(len>1e-12) || isnan(len) || isinf(len)) return false;
        if (-dot(axis,field)<=(sine+0.002)*len) return false;
    }
    return true;
}
#endif

bool visible(uint rec) {
    vec3 lo = point(rec+4u), hi = point(rec+8u);
    uint outsideAll = 63u;
    float closest = 1.0;
    vec2 screenMin = vec2(1e30), screenMax = vec2(-1e30);
    vec2 sampleMin = vec2(1e30), sampleMax = vec2(-1e30);
    bool safe = true;
    uint width = depth.words[0], height = depth.words[1];
    if (width<2u || height<2u || width>16384u || height>16384u) safe=false;
    mat4 av=mat4(abs(pc.vp[0]),abs(pc.vp[1]),abs(pc.vp[2]),abs(pc.vp[3]));
    mat4 am=mat4(abs(pc.model[0]),abs(pc.model[1]),abs(pc.model[2]),abs(pc.model[3]));

    for (uint corner=0u; corner<8u; ++corner) {
        vec3 p = vec3((corner&1u)!=0u ? hi.x : lo.x,
                      (corner&2u)!=0u ? hi.y : lo.y,
                      (corner&4u)!=0u ? hi.z : lo.z);
        vec4 local=vec4(p,1.0);
        vec4 clip = pc.vp * (pc.model * local);
        // Bound cancellation in the two matrix products using input
        // magnitudes, not the possibly tiny resulting clip coordinates.
        vec4 err=0.00001*(av*(am*abs(local)))+vec4(1e-7);
        if (any(isnan(clip)) || any(isinf(clip)) ||
            any(isnan(err)) || any(isinf(err))) {
            safe=false; outsideAll=0u; continue;
        }
        vec3 e=err.xyz+vec3(err.w);
        uint outside = 0u;
        if (clip.x < -clip.w-e.x) outside |= 1u;
        if (clip.x >  clip.w+e.x) outside |= 2u;
        if (clip.y < -clip.w-e.y) outside |= 4u;
        if (clip.y >  clip.w+e.y) outside |= 8u;
        if (clip.z < -err.z)      outside |= 16u;
        if (clip.z > clip.w+e.z) outside |= 32u;
        outsideAll &= outside;

        // Never consult depth across any clip plane, near-plane crossing,
        // perspective singularity, viewport edge or non-finite result.
        if (!(clip.w>err.w+1e-6) ||
            !(clip.z>err.z && clip.z<clip.w-e.z) ||
            !(abs(clip.x)<clip.w-e.x && abs(clip.y)<clip.w-e.y)) {
            safe=false;
        }
        if (safe) {
            vec3 ndc = clip.xyz/clip.w;
            vec3 ndcError=(err.xyz+abs(ndc)*err.w)/(clip.w-err.w);
            vec2 pixel = (ndc.xy*0.5+0.5)*vec2(width,height);
            vec2 pixelError=ndcError.xy*0.5*vec2(width,height);
            // Both the initial and resumed Vulkan render passes use the
            // same full-target negative-height viewport. Query its actual
            // depth rows: including reflected rows would miss off-centre
            // occluders and waste otherwise rejectable mesh tasks.
            vec2 depthPixel=vec2(pixel.x,float(height)-pixel.y);
            screenMin = min(screenMin,depthPixel-pixelError);
            screenMax = max(screenMax,depthPixel+pixelError);
            sampleMin = min(sampleMin,pixel-pixelError);
            sampleMax = max(sampleMax,pixel+pixelError);
            closest = min(closest,ndc.z-ndcError.z);
        }
    }

    bool coneHidden=false;
#ifdef HIZ_CONE_BACKFACE
    if (safe && outsideAll==0u) {
        coneHidden=provenConeBackface(rec,lo,hi);
    }
#endif
    bool hidden = false;
    if (safe && outsideAll==0u && !coneHidden) {
        ivec2 low = ivec2(floor(screenMin-vec2(1.5)));
        ivec2 high = ivec2(ceil(screenMax+vec2(1.5)));
        ivec2 extent = high-low+ivec2(1);
        uint mipLevels = depth.words[3];
        uint mip = 0u, mipOffset = 4u, mipWidth = width, mipHeight = height;
        ivec2 queryLow=low, queryHigh=high;
        // The entire screen rectangle is covered by the union of cells at
        // any mip, including odd-sized edge cells. Shift only valid >=0 XY.
        if (all(greaterThanEqual(low,ivec2(0))) &&
            all(lessThan(high,ivec2(width,height)))) {
            while (any(greaterThan(queryHigh-queryLow+ivec2(1),ivec2(16))) &&
                   mip+1u<mipLevels) {
                mipOffset += mipWidth*mipHeight;
                mipWidth = (mipWidth+1u)/2u;
                mipHeight = (mipHeight+1u)/2u;
                queryLow /= 2;
                queryHigh /= 2;
                ++mip;
            }
        }
        extent=queryHigh-queryLow+ivec2(1);
        if (all(greaterThanEqual(low,ivec2(0))) &&
            all(lessThan(high,ivec2(width,height))) &&
            all(greaterThan(extent,ivec2(0))) &&
            all(lessThanEqual(extent,ivec2(16)))) {
            hidden = true;
            for (int y=queryLow.y;hidden && y<=queryHigh.y;++y) {
                for (int x=queryLow.x;x<=queryHigh.x;++x) {
                    float d = uintBitsToFloat(depth.words[mipOffset+uint(y)*mipWidth+uint(x)]);
                    bool uncertain=!(d>=0.0 && d<=1.0);
#ifdef NY_VK_REVERSE_Z
                    uncertain = uncertain || d-0.002 <= 1.0-closest;
#else
                    uncertain = uncertain || d+0.002 >= closest;
#endif
                    if (uncertain) {
                        hidden=false;
                        break;
                    }
                }
            }
        }
    }
    bool sliverHidden=false;
#ifdef HIZ_SAMPLE_FREE
    // At one sample per pixel, a complete AABB missing every sample center
    // along either axis cannot rasterize. A flipped viewport preserves the
    // half-integer grid. Retain edge/clipped/uncertain bounds.
    if (safe && outsideAll==0u && !hidden && !coneHidden &&
        all(greaterThan(sampleMin,vec2(0.5))) &&
        all(lessThan(sampleMax,vec2(width,height)-vec2(0.5)))) {
        sliverHidden=any(greaterThan(ceil(sampleMin-vec2(0.75)),
                                   floor(sampleMax-vec2(0.25))));
    }
#endif
    if (hidden || coneHidden || sliverHidden) atomicAdd(depth.words[2],1u);
#ifdef HIZ_STATS
    // The counters live beyond every allocated mip, not in the depth data.
    // Only selected DAG groups call visible(), so emitted triangles measure
    // the actual GPU cut rather than the submitted source triangle count.
    if (width>=2u && height>=2u && width<=16384u && height<=16384u) {
        uint end=4u, w=width, h=height;
        for (;;) {
            end+=w*h;
            if (w==1u && h==1u) break;
            w=(w+1u)/2u; h=(h+1u)/2u;
        }
        if (outsideAll!=0u) atomicAdd(depth.words[end],1u);
        else if (hidden) atomicAdd(depth.words[end+1u],1u);
        else if (coneHidden) atomicAdd(depth.words[end+2u],1u);
        else if (sliverHidden) atomicAdd(depth.words[end+3u],1u);
        else {
            atomicAdd(depth.words[end+4u],1u);
            atomicAdd(depth.words[end+5u],data.words[rec+3u]);
        }
    }
#endif
    return outsideAll==0u && !hidden && !coneHidden && !sliverHidden;
}
// HIZ_VISIBILITY_END

bool taskVisible(uint id) {
    return visible(data.words[0]+id*12u);
}

shared uint accepted[32];
shared uint emitCount;
void main() {
    uint lane=gl_LocalInvocationIndex;
    uint id=gl_WorkGroupID.x*32u+lane;
    uint count=(data.words[1]-data.words[0])/12u;
    bool keep=false;
    if(id<count) keep=taskVisible(id);
    accepted[lane]=keep ? 1u : 0u;
    barrier();
    if(lane==0u){
        uint n=0u;
        for(uint i=0u;i<32u;++i){
            if(accepted[i]!=0u) meshletIDs[n++]=gl_WorkGroupID.x*32u+i;
        }
        emitCount=n;
    }
    barrier();
    EmitMeshTasksEXT(emitCount,1u,1u);
}
