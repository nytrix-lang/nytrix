#version 450
// Granular station: position-based grains on a hashed uniform grid.
// One substep is four dispatches (predict+clear, insert, solve, finalize);
// finalize on the frame's last substep also writes six billboard vertices
// per grain. Mirrored on the CPU by compute/grains.ny step_cpu.
//
// Binding 0, vec4: X (pos, w = spawn frame) [0,n), V [n,2n), P0 [2n,3n), P1 [3n,4n).
// Binding 1, uint: cell heads [0,T), next links [T,T+n). T is a power of two.
// Binding 2, uint: 16 words per vertex, 6 vertices per grain.
layout(local_size_x=64) in;
layout(std430,binding=0) buffer State { vec4 S[]; };
layout(std430,binding=1) buffer Grid { uint G[]; };
layout(std430,binding=2) writeonly buffer Vertices { uint words[]; };
layout(push_constant) uniform Params {
    uint mode; uint count; uint mask; uint tick;
    uint src; uint dst; uint emit; uint pad;
    vec4 camr;   // xyz camera right, w sprite radius
    vec4 camu;   // xyz camera up, w substep dt
    vec4 tray;   // x0 x1 z0 z1
    vec4 sphere; // centre, radius
    vec4 boxc;   // centre, floor y
    vec4 boxh;   // half extents, grain radius
    vec4 phys;   // gravity, static friction, kinetic friction, velocity keep
} pc;

const uint NONE=0xffffffffu;
const uint WALK=48u;

ivec3 cell(vec3 p,float h) { return ivec3(floor(p/h)); }
uint hash3(ivec3 c) {
    return ((uint(c.x)*73856093u)^(uint(c.y)*19349663u)^(uint(c.z)*83492791u))&pc.mask;
}

// Friction against a static surface: cancel the tangential part of this
// substep's displacement while it stays inside the static cone.
vec3 rub(vec3 p,vec3 x,vec3 n,float pen) {
    vec3 d=p-x;
    vec3 t=d-dot(d,n)*n;
    float lt=length(t);
    if(lt<1e-9) return p;
    if(lt<pc.phys.y*pen) return p-t;
    return p-t*min(pc.phys.z*pen/lt,1.0);
}

vec3 statics(vec3 p,vec3 x) {
    float r=pc.boxh.w;
    float fy=pc.boxc.w+r;
    if(p.y<fy) { float pen=fy-p.y; p.y=fy; p=rub(p,x,vec3(0,1,0),pen); }
    p.x=clamp(p.x,pc.tray.x+r,pc.tray.y-r);
    p.z=clamp(p.z,pc.tray.z+r,pc.tray.w-r);
    vec3 d=p-pc.sphere.xyz;
    float rr=pc.sphere.w+r, l=length(d);
    if(l<rr && l>1e-6) { vec3 n=d/l; p=pc.sphere.xyz+n*rr; p=rub(p,x,n,rr-l); }
    vec3 q=p-pc.boxc.xyz, h=pc.boxh.xyz+vec3(r);
    vec3 a=h-abs(q);
    if(a.x>0.0 && a.y>0.0 && a.z>0.0) {
        vec3 n=vec3(0);
        float pen;
        if(a.x<a.y && a.x<a.z) { n.x=sign(q.x); pen=a.x; }
        else if(a.y<a.z) { n.y=sign(q.y); pen=a.y; }
        else { n.z=sign(q.z); pen=a.z; }
        p+=n*pen;
        p=rub(p,x,n,pen);
    }
    return p;
}

uint pack_color(vec3 c) {
    uvec3 b=uvec3(clamp(c,0.0,1.0)*255.0+0.5);
    return b.x|(b.y<<8)|(b.z<<16)|0xff000000u;
}

void put(uint i,uint v,vec3 p,uint color) {
    uint b=(i*6u+v)*16u;
    words[b]=floatBitsToUint(p.x); words[b+1]=floatBitsToUint(p.y); words[b+2]=floatBitsToUint(p.z);
    words[b+3]=0u; words[b+4]=0u; words[b+5]=color;
    words[b+6]=0u; words[b+7]=0u; words[b+8]=0x3f800000u;
    words[b+9]=0x3f800000u; words[b+10]=0u; words[b+11]=0u; words[b+12]=0x3f800000u;
    words[b+13]=0u; words[b+14]=0u; words[b+15]=0u;
}

void sprite(uint i,vec3 p,bool live,float speed) {
    if(!live) { for(uint v=0u;v<6u;v++) put(i,v,vec3(0),0u); return; }
    float s=pc.camr.w;
    vec3 r=pc.camr.xyz*s, u=pc.camu.xyz*s;
    // Per-grain tone and a lit top edge: a small sphere's shading in two triangles.
    float h=fract(sin(float(i)*12.9898)*43758.5453);
    vec3 base=vec3(0.80,0.66,0.42)*(0.80+0.28*h);
    base=mix(base,vec3(0.95,0.85,0.62),clamp(speed*0.25,0.0,0.35));
    uint top=pack_color(base), low=pack_color(base*0.58);
    put(i,0u,p-r-u,low); put(i,1u,p+r-u,low); put(i,2u,p+r+u,top);
    put(i,3u,p-r-u,low); put(i,4u,p+r+u,top); put(i,5u,p-r+u,top);
}

void main() {
    uint i=gl_GlobalInvocationID.x;
    uint n=pc.count;
    uint T=pc.mask+1u;
    float dt=pc.camu.w;
    float r=pc.boxh.w;
    if(pc.mode==0u) {
        if(i<T) G[i]=NONE;
        if(i>=n) return;
        vec4 x=S[i];
        if(float(pc.tick)<x.w) { S[2u*n+i]=vec4(x.xyz,0.0); return; }
        vec4 v=S[n+i];
        v.y-=pc.phys.x*dt;
        S[n+i]=v;
        S[2u*n+i]=vec4(x.xyz+v.xyz*dt,1.0);
        return;
    }
    if(i>=n) return;
    if(pc.mode==1u) {
        vec4 p=S[2u*n+i];
        if(p.w<=0.0) return;
        uint h=hash3(cell(p.xyz,2.0*r));
        uint old=atomicExchange(G[h],i);
        G[T+i]=old;
        return;
    }
    if(pc.mode==2u) {
        vec4 p=S[pc.src+i];
        if(p.w<=0.0) { S[pc.dst+i]=p; return; }
        vec3 xi=S[i].xyz;
        vec3 dxi=p.xyz-xi;
        float d2=4.0*r*r;
        ivec3 c0=cell(S[2u*n+i].xyz,2.0*r);
        vec3 corr=vec3(0);
        float cnt=0.0;
        for(int dz=-1;dz<=1;dz++) for(int dy=-1;dy<=1;dy++) for(int dx=-1;dx<=1;dx++) {
            ivec3 c=c0+ivec3(dx,dy,dz);
            uint j=G[hash3(c)];
            for(uint k=0u;k<WALK && j!=NONE && j<n;k++) {
                uint nj=G[T+j];
                if(j!=i && cell(S[2u*n+j].xyz,2.0*r)==c) {
                    vec3 q=S[pc.src+j].xyz;
                    vec3 d=p.xyz-q;
                    float l2=dot(d,d);
                    if(l2<d2 && l2>1e-12) {
                        float l=sqrt(l2);
                        vec3 nn=d/l;
                        float ov=2.0*r-l;
                        corr+=0.5*ov*nn;
                        vec3 dp=dxi-(q-S[j].xyz);
                        vec3 t=dp-dot(dp,nn)*nn;
                        float lt=length(t);
                        if(lt>1e-9) {
                            if(lt<pc.phys.y*ov) corr-=0.5*t;
                            else corr-=0.5*t*min(pc.phys.z*ov/lt,1.0);
                        }
                        cnt+=1.0;
                    }
                }
                j=nj;
            }
        }
        vec3 np=p.xyz+(cnt>0.0 ? corr*min(1.0,1.6/cnt) : vec3(0));
        S[pc.dst+i]=vec4(statics(np,xi),1.0);
        return;
    }
    // mode 3: finalize, optionally emit.
    vec4 p=S[pc.src+i];
    vec4 x=S[i];
    if(p.w<=0.0) { if(pc.emit!=0u) sprite(i,x.xyz,false,0.0); return; }
    vec3 v=(p.xyz-x.xyz)/dt*pc.phys.w;
    float sp=length(v);
    if(sp>8.0) { v*=8.0/sp; sp=8.0; }
    // Creep below 0.1 m/s fades quadratically, so heaps come to rest.
    if(sp<0.1) v*=sp*10.0;
    S[i]=vec4(p.xyz,x.w);
    S[n+i]=vec4(v,0.0);
    if(pc.emit!=0u) sprite(i,p.xyz,true,sp);
}
