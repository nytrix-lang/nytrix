#version 450
// Small, opaque screen-space triangles. Coordinates are snapped
// to an eight-bit subpixel grid, depth is Vulkan's [0,1] window depth.
// The caller renders the hardware fallback first, copies its D32_SFLOAT and
// RGBA8 attachments into the pixel buffer, and initializes owners to UINT_MAX.
// Three dispatches separated by storage barriers determine depth, ownership,
// and color independently; a losing invocation can never overwrite color.
layout(local_size_x=64) in;
struct Triangle {
    ivec2 a; ivec2 b; ivec2 c;
    float za; float zb; float zc; uint rgba;
};
#ifdef NY_SMALL_PROJECTED
// Production lit geometry uses the same GPU model/VP transform as lit.vert.
// Snap coverage and D32 barycentrics on the same subpixel grid.
layout(std430,set=2,binding=1) buffer Pixels { uint data[]; };
layout(std430,set=2,binding=2) readonly buffer Attributes { uvec4 header; uint vertex[]; };
layout(push_constant) uniform Params {
    mat4 vp, model;
    uint width, height, first, count, pass, lequal;
} pc;
vec3 projected(uint word) {
    vec3 pos=uintBitsToFloat(uvec3(vertex[word],vertex[word+1],vertex[word+2]));
    vec4 clip=pc.vp*(pc.model*vec4(pos,1));
    vec3 ndc=clip.xyz/clip.w;
    vec2 halfExtent=vec2(pc.width,pc.height)*0.5;
    return vec3(fma(ndc.xy,vec2(halfExtent.x,-halfExtent.y),halfExtent),ndc.z);
}
float cross2(vec2 a,vec2 b){return a.x*b.y-a.y*b.x;}
#else
layout(std430,binding=0) readonly buffer Triangles { Triangle tri[]; };
layout(std430,binding=1) buffer Pixels { uint data[]; };
layout(push_constant) uniform Params { uint width, height, first, count, pass, lequal; } pc;
#endif

int edge(ivec2 a, ivec2 b, ivec2 p) {
    ivec2 d=b-a, q=p-a;
    return d.x*q.y-d.y*q.x;
}
bool topLeft(ivec2 a, ivec2 b) {
    ivec2 d=b-a;
    return d.y<0 || (d.y==0 && d.x>0);
}
bool inside(int e, ivec2 a, ivec2 b) {
    return e>0 || (e==0 && topLeft(a,b));
}
void main() {
    uint id=gl_GlobalInvocationID.x, n=pc.width*pc.height;
    if (pc.pass==3) {
        if (id<n) {
            data[n+id]=data[id];
            data[2*n+id]=0xffffffffu;
        }
        return;
    }
#ifndef NY_SMALL_PROJECTED
    if (pc.pass==2) {
        if (id<n && data[2*n+id]!=0xffffffffu) {
            uint key=data[2*n+id];
            uint owner=pc.lequal!=0u ? 0xfffffffeu-key : key;
            data[3*n+id]=tri[owner].rgba;
        }
        return;
    }
#endif
    if (id>=pc.count) return;
    uint owner=pc.first+id;
#ifdef NY_SMALL_PROJECTED
    uint base=owner*48u;
    vec3 pa=projected(base),pb=projected(base+16u),pcp=projected(base+32u);
    Triangle t=Triangle(ivec2(roundEven(pa.xy*256.0)),ivec2(roundEven(pb.xy*256.0)),
        ivec2(roundEven(pcp.xy*256.0)),pa.z,pb.z,pcp.z,0u);
    vec2 ab=pb.xy-pa.xy,ac=pcp.xy-pa.xy;
    float planeArea=cross2(ab,ac);
    if(abs(planeArea)<1e-12) return;
#else
    Triangle t=tri[owner];
#endif
    // Classification must send every other primitive to hardware. Keep this
    // defensive bound before edge arithmetic, which uses 32-bit integers.
    ivec2 low=min(t.a,min(t.b,t.c)), high=max(t.a,max(t.b,t.c));
    if (any(lessThan(low,ivec2(0))) ||
        any(greaterThan(high,ivec2(pc.width,pc.height)*256)) ||
        any(greaterThan(high-low,ivec2(32*256)))) return;
    int area=edge(t.a,t.b,t.c);
    if (area==0) return;
    if (area<0) {
        ivec2 v=t.b; t.b=t.c; t.c=v;
        float z=t.zb; t.zb=t.zc; t.zc=z;
        area=-area;
    }
    ivec2 lo=max(min(t.a,min(t.b,t.c))>>8,ivec2(0));
    ivec2 hi=min(max(t.a,max(t.b,t.c))>>8,ivec2(pc.width,pc.height)-1);
    for (int y=lo.y; y<=hi.y; ++y) {
        for (int x=lo.x; x<=hi.x; ++x) {
            ivec2 p=ivec2(x,y)*256+128;
            int ea=edge(t.b,t.c,p), eb=edge(t.c,t.a,p), ec=edge(t.a,t.b,p);
            if (!inside(ea,t.b,t.c) || !inside(eb,t.c,t.a) || !inside(ec,t.a,t.b)) continue;
            float z=t.za+(t.zb-t.za)*(float(eb)/float(area))+(t.zc-t.za)*(float(ec)/float(area));
            if (!(z>=0.0 && z<=1.0)) continue;
            uint d=floatBitsToUint(z==0.0 ? 0.0 : z);
            uint pixel=uint(y)*pc.width+uint(x);
            // Hardware was drawn first. LESS keeps the first equal-depth
            // primitive; LEQUAL keeps the last. Reverse the ownership key
            // for LEQUAL so the same unsigned atomicMin elects the winner.
            if (d>data[pixel] || (pc.lequal==0u && d==data[pixel])) continue;
            if (pc.pass==0) atomicMin(data[n+pixel],d);
            else if (d==data[n+pixel])
                atomicMin(data[2*n+pixel],pc.lequal!=0u ? 0xfffffffeu-owner : owner);
        }
    }
}
