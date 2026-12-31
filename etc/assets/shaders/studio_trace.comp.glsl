#version 450
// One wave adds one sample per pixel. The geometry is the Studio snapshot,
// compacted to float32 with forward skip indices and packed RGB owners.
layout(local_size_x=8,local_size_y=8) in;
layout(binding=0,std430) readonly buffer Scene { float data[]; };
struct Pixel {
    vec4 mean;       // linear RGB and luminance M2
    vec4 normal;     // primary normal and depth
    vec4 position;   // primary hit and material
    uvec4 packed;    // display RGBA8
};
layout(binding=1,std430) buffer Image { Pixel pixels[]; };
layout(push_constant) uniform View {
    mat4 inverseClip;
    vec4 sun;        // direction and solid angle / 2 pi
    vec4 tint;
    uvec4 image;     // width, height, sample, bounce limit
    uvec4 scene;     // node count, pass
} pc;

float random01(uint seed) {
    uint a=seed*1664525u+1013904223u;
    uint b=(a^(a>>16))*2246822519u;
    return float((b^(b>>13))&0xffffffu)/16777216.;
}

vec3 xyz(uint k) { return vec3(data[k],data[k+1],data[k+2]); }

bool trace(vec3 o,vec3 d,inout float dist,bool shadow,out vec3 n,out uint color) {
    vec3 inv=1./mix(d,vec3(1e-24),lessThan(abs(d),vec3(1e-24)));
    uint end=pc.scene.x*9u, node=0u, hit=0u;
    while(node<end) {
        vec3 a=(xyz(node)-o)*inv,b=(xyz(node+3u)-o)*inv;
        vec3 lo=min(a,b),hi=max(a,b);
        float enter=max(max(lo.x,lo.y),max(lo.z,0.));
        float leave=min(min(hi.x,hi.y),min(hi.z,dist));
        if(enter>leave+1e-5) { node=uint(data[node+8u])*9u; continue; }
        uint first=end+uint(data[node+6u])*13u;
        uint stop=first+uint(data[node+7u])*13u;
        node+=9u;
        for(uint k=first;k<stop;k+=13u) {
            vec3 p=xyz(k), ab=xyz(k+3u)-p, ac=xyz(k+6u)-p;
            vec3 crossD=cross(d,ac), off=o-p;
            float det=dot(ab,crossD);
            if(abs(det)<1e-12) continue;
            float u=dot(off,crossD)/det;
            if(u<0. || u>1.) continue;
            vec3 q=cross(off,ab);
            float v=dot(d,q)/det;
            if(v<0. || u+v>1.) continue;
            float t=dot(ac,q)/det;
            if(t<=1e-6 || t>=dist) continue;
            if(shadow) return true;
            hit=k;
            dist=t;
        }
    }
    if(hit==0u) return false;
    n=xyz(hit+9u);
    if(dot(n,d)>0.) n=-n;
    color=uint(data[hit+12u]);
    return true;
}

bool blocked(vec3 o,vec3 d,float distanceLimit) {
    vec3 n;
    uint rgb;
    return trace(o,d,distanceLimit,true,n,rgb);
}

vec3 keyLight(uint seed) {
    vec3 s=pc.sun.xyz;
    if(pc.sun.w<=0. || dot(s,s)<0.5) return s;
    vec3 t=dot(s.xz,s.xz)>1e-12 ? normalize(vec3(s.z,0.,-s.x)) : vec3(1.,0.,0.);
    float c=1.-pc.sun.w*random01(seed+11u), a=6.28318530718*random01(seed+12u);
    return s*c+sqrt(max(0.,1.-c*c))*(t*cos(a)+cross(s,t)*sin(a));
}

vec3 path(vec3 o,vec3 d,uint seed,inout Pixel pixel) {
    vec3 sum=vec3(0.), throughput=vec3(1.);
    uint mode=pc.scene.y;
    for(uint depth=0u;depth<=pc.image.w;++depth) {
        float dist=1e12;
        vec3 n;
        uint rgb;
        if(!trace(o,d,dist,false,n,rgb)) {
            if(mode==0u || (depth>0u && (mode==5u || mode==7u)))
                sum+=throughput*(.15+.32*max(0.,d.y))*vec3(.72,.88,1.);
            break;
        }
        o+=d*dist;
        if(depth==0u && pc.image.z==0u) {
            pixel.position=vec4(o,float(rgb));
            pixel.normal=vec4(n,dist);
        }
        vec3 albedo=unpackUnorm4x8(rgb).rgb;
        if(mode==1u) return albedo;
        if(mode==2u) return .5+.5*n;
        if(mode==3u) return vec3(1./(1.+dist));
        o+=n*max(1e-5,2e-6*max(max(abs(o.x),abs(o.y)),abs(o.z)));
        if(mode!=5u || depth>0u) throughput*=albedo;
        uint rnd=seed+71u*depth;
        if(mode==0u || mode==6u || depth>0u) {
            vec3 light=keyLight(rnd);
            float cosine=dot(n,light);
            if(cosine>0. && !blocked(o,light,1e12)) sum+=throughput*cosine*pc.tint.rgb;
        }
        if(mode==6u || (depth==pc.image.w && mode!=4u)) break;
        float angle=6.283185307*random01(rnd+3u), h=2.*random01(rnd+4u)-1.;
        float r=sqrt(max(0.,1.-h*h));
        vec3 lobe=n+vec3(r*cos(angle),h,r*sin(angle));
        d=dot(lobe,lobe)>1e-12 ? normalize(lobe) : n;
        if(mode==4u) return vec3(blocked(o,d,1.) ? 0. : 1.);
    }
    return sum;
}

void main() {
    uvec2 at=gl_GlobalInvocationID.xy;
    if(any(greaterThanEqual(at,pc.image.xy))) return;
    uint i=at.x+pc.image.x*at.y, wave=pc.image.z;
    uint seed=wave*10000019u+i*719u;
    vec2 uv=(vec2(at)+vec2(random01(seed),random01(seed+1u)))*2./vec2(pc.image.xy)-1.;
    uv.y=-uv.y;
    vec4 a=pc.inverseClip*vec4(uv,0.,1.),b=a+.5*pc.inverseClip[2];
    Pixel p;
    if(wave==0u) p=Pixel(vec4(0.),vec4(0.),vec4(0.),uvec4(0));
    else p=pixels[i];
    vec3 color=vec3(0.);
    if(abs(a.w)>1e-15 && abs(b.w)>1e-15) {
        vec3 o=a.xyz/a.w,d=b.xyz/b.w-o;
        if(dot(d,d)>1e-24) color=path(o,normalize(d),seed,p);
    }
    vec3 change=color-p.mean.rgb;
    p.mean.rgb+=change/float(wave+1u);
    vec3 luma=vec3(.2126,.7152,.0722);
    p.mean.w+=dot(change,luma)*dot(color-p.mean.rgb,luma);
    p.packed.x=packUnorm4x8(vec4(sqrt(clamp(p.mean.rgb,0.,1.)),1.));
    pixels[i]=p;
}
