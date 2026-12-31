#version 450
#extension GL_GOOGLE_include_directive : require
#include "display.glsl"
#extension GL_EXT_nonuniform_qualifier : enable
// Lit glTF material shader.
//
// One physically based model shared by every lit pipeline: the full variant
// compiles this file as is, the fast variants prepend NY_LIT_FAST (and
// NY_FAST_ENV_ONLY when the scene has no punctual lights). Fast draws are
// limited by scene.ny to untextured metallic/roughness materials without
// extensions, so the compiled-out paths are exactly the ones whose inputs are
// zero for those draws.
//
// Model: glTF 2.0 metallic-roughness (KHR_materials_specular/ior aware),
// specular-glossiness, clearcoat, sheen, iridescence (thin-film), anisotropy,
// transmission + volume (Beer-Lambert) + dispersion, diffuse transmission and
// emissive strength. Image based lighting uses the box-filtered mip chain of
// the lat-long environment; punctual lights follow KHR_lights_punctual.
#ifdef NY_SMALL_RASTER_SHADE
#include "rasterhead.glsl"
#else
layout(location=0) in vec4 vColor ;
layout(location=1) in vec2 vUV ;
layout(location=2) in vec3 vNormal ;
layout(location=3) flat in uint vTexIndex ;
layout(location=4) in vec3 vWorldPos ;
layout(location=5) in vec4 vTangent ;
layout(location=6) in vec2 vUV2 ;
layout(location=7) flat in int vPartIdx ;
#endif
#ifdef NY_SMALL_RASTER_SHADE
layout(push_constant) uniform PC { mat4 vp ; mat4 model; int isMask; int isUnlit; uint baseColor; uint material; int viewportW; int viewportH; uint bsdf4Packed; uint bsdf5Packed; layout(offset=160) vec3 camPos; layout(offset=172) uint emissivePacked; layout(offset=176) uint emissiveTexIndex; layout(offset=180) uint baseTexIndex; layout(offset=184) uint alphaPacked; layout(offset=188) uint occlusionTexIndex; layout(offset=192) uint bsdf0Packed; layout(offset=196) uint bsdf1Packed; layout(offset=200) uint bsdf2Packed; layout(offset=204) uint bsdf3Packed; layout(offset=208) uint baseUvXf0; layout(offset=212) uint baseUvXf1; layout(offset=216) uint normalUvXf0; layout(offset=220) uint normalUvXf1; layout(offset=224) uint mrUvXf0; layout(offset=228) uint mrUvXf1; layout(offset=232) uint occlusionUvXf0; layout(offset=236) uint occlusionUvXf1; layout(offset=240) uint emissiveUvXf0; layout(offset=244) uint emissiveUvXf1; layout(offset=248) uint normalTexIndex; layout(offset=252) uint mrTexIndex; } pc;
#define NY_CAM_POS pc.camPos
#else
// PCD packs camPos as three floats (not vec3) so the std430 push-constant
// layout keeps every later word at its historical byte offset: the renderer
// writes these words by offset, so 160/164/168/172... must not shift.
struct PCD { mat4 vp ; mat4 model; int isMask; int isUnlit; uint baseColor; uint material; int viewportW; int viewportH; uint bsdf4Packed; uint bsdf5Packed; float camPosX; float camPosY; float camPosZ; uint emissivePacked; uint emissiveTexIndex; uint baseTexIndex; uint alphaPacked; uint occlusionTexIndex; uint bsdf0Packed; uint bsdf1Packed; uint bsdf2Packed; uint bsdf3Packed; uint baseUvXf0; uint baseUvXf1; uint normalUvXf0; uint normalUvXf1; uint mrUvXf0; uint mrUvXf1; uint occlusionUvXf0; uint occlusionUvXf1; uint emissiveUvXf0; uint emissiveUvXf1; uint normalTexIndex; uint mrTexIndex; } ;
layout(push_constant, std430) uniform PCB { PCD pcg ; } ;
// Writable copy: multi-draw-indirect draws overwrite the per-part words from
// the part-data SSBO below; scalar draws use the pushed values verbatim.
PCD pc ;
// Per-part draw data for the multi-draw-indirect static path (lit.vert.glsl
// documents the layout).
struct PartData { mat4 model ; uint m[32] ; } ;
layout(set = 1, binding = 1, std430) readonly buffer PartDataBuf { PartData parts[] ; } ;
#define NY_CAM_POS vec3(pc.camPosX, pc.camPosY, pc.camPosZ)
#endif
layout(set=0, binding=0) uniform sampler2D texSamplers[1024] ;
#ifndef NY_SMALL_RASTER_SHADE
layout(location=0) out vec4 outColor ;
#endif

const float PI = 3.141592653589793 ;
// Smallest GGX alpha. alpha = roughness^2, so this keeps D finite for
// roughness 0 (peak 1/(PI*alpha^2) ~ 3e5) without visibly widening the lobe.
const float MIN_ALPHA = 1.0e-3 ;
// Viewer light rig used only when the asset has no KHR_lights_punctual
// lights: one directional key light in front of and above the subject.
// Radiometric units match KHR_lights_punctual directional intensity (lux).
const vec3 DEFAULT_KEY_DIR = vec3(-0.40, 0.82, 0.42) ;
const vec3 DEFAULT_KEY_COLOR = vec3(1.0, 0.98, 0.95) ;

// ---------------------------------------------------------------- encoding
float bayer4x4(vec2 fragXY){
#ifdef NY_VK_BRANCHLESS_OFF
  ivec2 p = ivec2(mod(floor(fragXY), 4.0)) ;
  const float table[16] = float[16](0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0, 3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0) ;
  return (table[p.x + p.y * 4] + 0.5) / 16.0 ;
#else
  // Exact 4x4 Bayer rank, without a dynamically indexed local array.
  uvec2 p = uvec2(ivec2(floor(fragXY))) & uvec2(3u);
  uint xy = p.x ^ p.y;
  uint rank = ((xy & 1u) << 3u) | ((p.y & 1u) << 2u) |
              (xy & 2u) | (p.y >> 1u);
  return (float(rank) + 0.5) / 16.0;
#endif
}
// The GPU GIBS pass gathers indexed surfel outgoing radiance per 16x16
// tile. Reject samples across geometry discontinuities before applying the
// diffuse lobe. The second half of the atlas stores the receiver normal/depth.
vec3 sampleGibsIrradiance(vec3 normal){
  if(scene.shadowOptions.w<1.0) return vec3(0);
  uint slot=uint(scene.shadowOptions.w)-1u;
  ivec2 extent=textureSize(texSamplers[nonuniformEXT(slot)],0);
  int tiles=extent.x/2;
  float z=gl_FragCoord.z;
#ifdef NY_VK_REVERSE_Z
  z=1.0-z;
#endif
  // Edge-aware bilinear upsample over the four nearest tile centres: one
  // fetch per tile left 16 px blocks with hard steps between them. Each
  // tile counts by its bilinear share times how well its receiver normal
  // and depth match this pixel; the result is renormalised, so the bounce
  // stays smooth across a wall and still stops at its edges.
#ifdef NY_SMALL_RASTER_SHADE
  vec2 depthSlope=rasterDepthSlope;
#ifdef NY_VK_REVERSE_Z
  depthSlope=-depthSlope;
#endif
#else
  vec2 depthSlope=vec2(dFdx(z),dFdy(z));
#endif
  vec2 t=gl_FragCoord.xy/16.0-0.5;
  ivec2 b0=ivec2(floor(t));
  vec2 f=t-vec2(b0);
  vec3 sum=vec3(0); float wsum=0.0;
  for(int k=0;k<4;k++){
    ivec2 o=ivec2(k&1,k>>1);
    ivec2 q=clamp(b0+o,ivec2(0),ivec2(tiles-1,extent.y-1));
    vec4 bounce=texelFetch(texSamplers[nonuniformEXT(slot)],q,0);
    if(bounce.a<0.5) continue;
    vec4 receiver=texelFetch(texSamplers[nonuniformEXT(slot)],q+ivec2(tiles,0),0);
    float bil=(o.x==1?f.x:1.0-f.x)*(o.y==1?f.y:1.0-f.y);
    float normalWeight=smoothstep(0.7,0.95,dot(normal,receiver.xyz));
    // Hardware depth is affine across a projected triangle. Compare at
    // the same pixel even on grazing floors and narrow, tilted receivers.
    int lane=int(bounce.a)-1;
    vec2 samplePixel=vec2(q*16+ivec2(lane&15,lane>>4))+0.5;
    float predicted=z+dot(depthSlope,samplePixel-gl_FragCoord.xy);
    float depthWeight=1.0-smoothstep(0.00035,0.0016,abs(predicted-receiver.w));
    float w=bil*normalWeight*depthWeight;
    sum+=bounce.rgb*w; wsum+=w;
  }
  // Normalise once and fade out isolated, low-confidence samples.
  return sum*(smoothstep(0.0,0.22,wsum)/max(wsum,1e-6));
}
vec3 sampleVoxelIrradiance(vec3 world){
  if(scene.voxelAtlas.x < 1.0) return vec3(0.0);
  uint tex = uint(scene.voxelAtlas.x) - 1u;
  int res = int(scene.voxelAtlas.y), tiles = abs(int(scene.voxelAtlas.z));
  // res == 0 is an explicitly imported glTF UV2 atlas. Its texture format
  // performs sRGB decoding when authored as sRGB; linear maps stay linear.
  if(res==0) return texture(texSamplers[nonuniformEXT(tex)],clamp(vUV2,vec2(0),vec2(1))).rgb;
  vec3 p = (scene.worldToVoxel * vec4(world,1.0)).xyz;
  if(any(lessThan(p,vec3(-0.002))) || any(greaterThan(p,vec3(float(res)+0.002)))) return vec3(0.0);
  p = clamp(p-vec3(0.5),vec3(0.0),vec3(res-1));
  ivec3 cell = ivec3(floor(p));
  vec3 f = fract(p);
  vec3 energy = vec3(0.0);
  float support = 0.0;
  for(int z=0;z<2;z++){
    for(int y=0;y<2;y++){
      for(int x=0;x<2;x++){
        ivec3 q = min(cell+ivec3(x,y,z),ivec3(res-1));
        ivec2 uv = q.xy + ivec2(q.z%tiles,q.z/tiles)*res;
        vec4 baked = texelFetch(texSamplers[nonuniformEXT(tex)],uv,0);
        float weight = baked.a * (x==0 ? 1.0-f.x : f.x) * (y==0 ? 1.0-f.y : f.y) * (z==0 ? 1.0-f.z : f.z);
        support += weight;
        energy += weight*baked.rgb*baked.rgb;
      }
    }
  }
  return energy/max(support,0.25);
}

// VRP1: one RGBA8 header texel, 256 palette texels, byte-indexed full
// resolution volume, then 2x/4x/8x one-bit occupancy levels.
int voxelPackedAlign(int n){return (n+3)&~3;}
int voxelPackedMaskBytes(int res,int scale){
  int dim=(res+scale-1)/scale;
  return voxelPackedAlign((dim*dim*dim+7)/8);
}
uint voxelPackedByte(uint tex,int offset){
  int t=offset/4;
  vec4 v=texelFetch(texSamplers[nonuniformEXT(tex)],ivec2(t%256,t/256),0);
  return uint(round(v[offset&3]*255.0));
}
bool voxelPackedFormat(uint tex,int res){
  int bytes=1028+voxelPackedAlign(res*res*res)+voxelPackedMaskBytes(res,2)
    +voxelPackedMaskBytes(res,4)+voxelPackedMaskBytes(res,8);
  if(textureSize(texSamplers[nonuniformEXT(tex)],0)!=ivec2(256,(bytes+1023)/1024)) return false;
  return all(equal(uvec4(round(texelFetch(texSamplers[nonuniformEXT(tex)],ivec2(0),0)*255.0)),uvec4(86,82,80,1)));
}
bool voxelPackedOccupied(uint tex,int res,int scale,ivec3 cell){
  int base=1028+voxelPackedAlign(res*res*res);
  if(scale>=4) base+=voxelPackedMaskBytes(res,2);
  if(scale>=8) base+=voxelPackedMaskBytes(res,4);
  int dim=(res+scale-1)/scale;
  ivec3 q=cell/scale;
  int index=q.x+dim*(q.y+dim*q.z);
  return (voxelPackedByte(tex,base+index/8)&(1u<<uint(index&7)))!=0u;
}
vec4 tracePackedVoxel(uint tex,vec3 p,vec3 dir,int res,bool crossedEmpty){
  ivec3 cell=ivec3(floor(p));
  float time=0.0;
  vec3 inv=1.0/mix(-max(abs(dir),vec3(1e-8)),max(abs(dir),vec3(1e-8)),greaterThanEqual(dir,vec3(0)));
  for(int iteration=0;iteration<3*res+8;iteration++){
    if(any(lessThan(cell,ivec3(0))) || any(greaterThanEqual(cell,ivec3(res)))) break;
    int block=1;
    if(!voxelPackedOccupied(tex,res,8,cell)) block=8;
    else if(!voxelPackedOccupied(tex,res,4,cell)) block=4;
    else if(!voxelPackedOccupied(tex,res,2,cell)) block=2;
    if(block>1) crossedEmpty=true;
    else {
      uint index=voxelPackedByte(tex,1028+cell.x+res*(cell.y+res*cell.z));
      if(index==0u) crossedEmpty=true;
      else if(crossedEmpty){
        int t=int(index)+1;
        vec3 encoded=texelFetch(texSamplers[nonuniformEXT(tex)],ivec2(t%256,t/256),0).rgb;
        return vec4(encoded*encoded,1.0);
      }
    }
    ivec3 lower=(cell/block)*block;
    vec3 boundary=vec3(lower)+mix(vec3(0),vec3(block),greaterThan(dir,vec3(0)));
    vec3 next=(boundary-p)*inv;
    next=mix(next,vec3(1e30),lessThan(abs(dir),vec3(1e-8)));
    float t=min(next.x,min(next.y,next.z));
    if(t<=time) t=time+1e-5;
    vec3 at=p+dir*t;
    ivec3 advanced=ivec3(floor(at));
    // At exact block boundaries, choose the cell entered in each tied
    // axis. Preserve untied coordinates; never jump over a thin cell.
    bvec3 crossed=lessThanEqual(next,vec3(t+1e-6));
    ivec3 entered=lower+mix(ivec3(-1),ivec3(block),greaterThan(dir,vec3(0)));
    cell=mix(advanced,entered,crossed);
    time=t;
  }
  return vec4(0.0);
}

// Captured world-space reflection pages: RGB is sqrt-encoded radiance,
// alpha is ray-hit support. Interpolate in linear light and preserve misses.
vec4 worldReflectionPage(uint tex,vec2 uv,ivec2 base,ivec2 dim,bool wrapX){
  vec2 p=uv*vec2(dim)-0.5;
  ivec2 at=ivec2(floor(p));
  vec2 f=fract(p);
  vec3 radiance=vec3(0.0);
  float support=0.0;
  for(int y=0;y<2;y++) for(int x=0;x<2;x++){
    ivec2 q=at+ivec2(x,y);
    q.x=wrapX ? (q.x+dim.x)%dim.x : clamp(q.x,0,dim.x-1);
    q.y=clamp(q.y,0,dim.y-1);
    vec4 c=texelFetch(texSamplers[nonuniformEXT(tex)],base+q,0);
    float w=c.a*(x==0?1.0-f.x:f.x)*(y==0?1.0-f.y:f.y);
    radiance+=w*c.rgb*c.rgb; support+=w;
  }
  return vec4(radiance/max(support,1e-6),support);
}
vec4 worldSpecularProbes(uint tex,vec3 p,vec3 dir,float res){
  if(any(lessThan(p,vec3(0.0))) || any(greaterThan(p,vec3(res)))) return vec4(0.0);
  vec2 uv=vec2(atan(dir.z,dir.x)/6.28318530718+0.5,acos(clamp(dir.y,-1.0,1.0))/3.14159265359);
  vec3 f=clamp(p/res*2.0-0.5,0.0,1.0);
  vec3 radiance=vec3(0.0);
  float support=0.0;
  for(int i=0;i<8;i++){
    vec3 w=mix(1.0-f,f,vec3(i&1,(i>>1)&1,(i>>2)&1));
    vec4 c=worldReflectionPage(tex,uv,ivec2((i%4)*32,1+(i/4)*16),ivec2(32,16),true);
    float a=w.x*w.y*w.z*c.a;
    radiance+=a*c.rgb; support+=a;
  }
  return vec4(radiance/max(support,1e-6),support);
}
vec4 worldPlanarReflection(uint tex,vec3 p,vec3 dir,vec3 n,float res){
  uvec4 meta=uvec4(round(texelFetch(texSamplers[nonuniformEXT(tex)],ivec2(1,0),0)*255.0));
  int axis=int(meta.x);
  if(axis>2) return vec4(0.0);
  float plane=float(meta.y+meta.z*256u)*res/65535.0;
  float side=meta.w!=0u?1.0:-1.0;
  if(abs(p[axis]-plane)>0.1 || abs(n[axis])<0.98 || dir[axis]*side<=0.0) return vec4(0.0);
  vec2 uv=vec2(p[(axis+1)%3],p[(axis+2)%3])/res;
  if(any(lessThan(uv,vec2(0.0))) || any(greaterThan(uv,vec2(1.0)))) return vec4(0.0);
  return worldReflectionPage(tex,uv,ivec2(0,1),ivec2(64,64),false);
}
vec4 traceVoxelReflection(vec3 world, vec3 ray, vec3 normal){
  if(scene.voxelAtlas.w < 1.0) return vec4(0.0);
  uint tex = uint(scene.voxelAtlas.w)-1u;
  int res = int(scene.voxelAtlas.y), tiles = abs(int(scene.voxelAtlas.z));
  vec3 p = (scene.worldToVoxel*vec4(world,1.0)).xyz;
  mat3 basis = mat3(scene.worldToVoxel);
  vec3 dir = normalize(basis*ray);
  ivec2 size=textureSize(texSamplers[nonuniformEXT(tex)],0);
  if(size==ivec2(128,33) || size==ivec2(64,65)){
    uvec4 tag=uvec4(round(texelFetch(texSamplers[nonuniformEXT(tex)],ivec2(0),0)*255.0));
    if(size==ivec2(128,33) && tag==uvec4(87,83,80,1)) return worldSpecularProbes(tex,p,dir,float(res));
    if(size==ivec2(64,65) && tag==uvec4(87,80,76,1))
      return worldPlanarReflection(tex,p,dir,normalize(basis*normal),float(res));
  }
  p += normalize(basis*normal)*0.25;
  // Clip the ray to the volume before walking cells. A displaced or
  // normal-mapped receiver may sit just outside the conservative bounds.
  vec3 safeDir = mix(-max(abs(dir),vec3(1e-8)), max(abs(dir),vec3(1e-8)), greaterThanEqual(dir,vec3(0)));
  vec3 a = -p/safeDir, b = (vec3(res)-p)/safeDir;
  vec3 entry = min(a,b), exit = max(a,b);
  float start = max(0.0,max(entry.x,max(entry.y,entry.z)));
  if(start>=min(exit.x,min(exit.y,exit.z))) return vec4(0.0);
  p += dir*(start+0.0001);
  if(voxelPackedFormat(tex,res)) return tracePackedVoxel(tex,p,dir,res,start>0.01);
  ivec3 cell = ivec3(floor(p));
  // The compute cache is exact when the candidate hit precedes any
  // crossing on a different axis. Other rays use full voxel traversal.
  ivec2 atlasSize = ivec2(tiles*res,((res+tiles-1)/tiles)*res);
  if(start<0.01 && textureSize(texSamplers[nonuniformEXT(tex)],0)==atlasSize*3 &&
     all(greaterThanEqual(cell,ivec3(0))) && all(lessThan(cell,ivec3(res)))){
    vec3 speed = abs(dir);
    int axis = speed.x>=speed.y && speed.x>=speed.z ? 0 : (speed.y>=speed.z ? 1 : 2);
    int page = 1+axis*2+(dir[axis]<0.0 ? 1 : 0);
    ivec2 uv = cell.xy+ivec2(cell.z%tiles,cell.z/tiles)*res+ivec2(page%3,page/3)*atlasSize;
    vec4 cached = texelFetch(texSamplers[nonuniformEXT(tex)],uv,0);
    float cells = round(cached.a*255.0);
    vec3 remaining = mix(fract(p),1.0-fract(p),greaterThan(dir,vec3(0.0)));
    float hitTime = (cells-1.0+remaining[axis])/speed[axis];
    int across = (axis+1)%3, other = (axis+2)%3;
    if(cells>=1.0 && hitTime*speed[across]<remaining[across]-1e-5 &&
       hitTime*speed[other]<remaining[other]-1e-5) return vec4(cached.rgb*cached.rgb,1.0);
  }
  ivec3 stepAxis = ivec3(sign(dir));
  vec3 stepTime = 1.0/max(abs(dir),vec3(1e-8));
  vec3 next = mix(fract(p),1.0-fract(p),greaterThan(dir,vec3(0.0)))*stepTime;
  bool crossedEmpty = start>0.01;
  for(int iteration=0;iteration<3*res;iteration++){
    if(any(lessThan(cell,ivec3(0))) || any(greaterThanEqual(cell,ivec3(res)))) break;
    ivec2 uv = cell.xy+ivec2(cell.z%tiles,cell.z/tiles)*res;
    vec4 baked = texelFetch(texSamplers[nonuniformEXT(tex)],uv,0);
    if(baked.a<0.5){crossedEmpty=true;}
    else if(crossedEmpty){
      return vec4(baked.rgb*baked.rgb,1.0);
    }
    float time = min(next.x,min(next.y,next.z));
    bvec3 hit = lessThanEqual(next,vec3(time+1e-6));
    cell += mix(ivec3(0),stepAxis,hit);
    next += mix(vec3(0.0),stepTime,hit);
  }
  return vec4(0.0);
}

vec3 projectedReflection(vec3 world,vec3 normal,vec3 fallback){
  vec4 clip = pc.vp*vec4(world,1.0);
  mat4 rows = transpose(pc.vp);
  vec3 right = cross(rows[1].xyz,rows[3].xyz);
  float det = dot(rows[0].xyz,right);
  if(abs(det)<1e-9 || clip.w<=0.0) return fallback;
  vec3 up = cross(rows[3].xyz,rows[0].xyz);
  vec3 ray = (clip.x*right+clip.y*up+clip.w*cross(rows[0].xyz,rows[1].xyz))/det;
  return reflect(normalize(ray),normal);
}

vec3 unpackEmissive(uint p){
  float s = float((p >> 24u) & 255u) * (64.0 / 255.0);
#ifdef NY_VK_BRANCHLESS_OFF
  if(s <= 0.0) return vec3(0.0);
#endif
  return vec3(float(p & 255u), float((p >> 8u) & 255u), float((p >> 16u) & 255u)) * (s / 255.0);
}
vec4 unpackColor(uint p){ return vec4(float(p & 255u), float((p >> 8u) & 255u), float((p >> 16u) & 255u), float((p >> 24u) & 255u)) / 255.0 ; }
vec3 unpackRgb8(uint p){ return vec3(float(p & 255u), float((p >> 8u) & 255u), float((p >> 16u) & 255u)) / 255.0 ; }
float unpackByte(uint p, uint shift){ return float((p >> shift) & 255u) / 255.0 ; }
float decodeUvOffset16(uint q){ return mix(-8.0, 8.0, float(q) / 65535.0) ; }
float decodeUvScale11(uint q){
  uint v = q & 2047u ;
  return v == 0u ? 1.0 : (float(v) / 2047.0) * 64.0 - 32.0;
}
float decodeUvRot8(uint q){ return (float(q & 255u) / 255.0) * (2.0 * PI) - PI ; }
float decodeAnisoRot7(uint q){ return (q == 64u) ? 0.0 : ((float(q & 127u) / 127.0) * (2.0 * PI) - PI) ; }
vec2 applyUvXf(vec2 uv, uint xf0, uint xf1){
  if((xf1 & 0x80000000u) != 0u){ return uv ; }
  if(xf0 == 0u && (xf1 & 0x3fffffffu) == 0u){ return uv ; }
  vec2 off = vec2(decodeUvOffset16(xf0 & 65535u), decodeUvOffset16((xf0 >> 16u) & 65535u)) ;
  vec2 scl = vec2(decodeUvScale11(xf1 & 2047u), decodeUvScale11((xf1 >> 11u) & 2047u)) ;
  uint rotBits = (xf1 >> 22u) & 255u ;
  float rot = (rotBits == 128u) ? 0.0 : decodeUvRot8(rotBits) ;
  vec2 suv = uv * scl ;
  float cr = cos(rot) ;
  float sr = sin(rot) ;
  // KHR_texture_transform: scale, rotate (CW in UV), then offset.
  return vec2(cr * suv.x + sr * suv.y, -sr * suv.x + cr * suv.y) + off ;
}
// World effects (smoke, sparks, glow, brass, chips). The kind is the band of
// vUV.x, so one stream of plain vertices carries every shape without textures.
float fxHash(vec3 p){ p=fract(p*vec3(.1031,.1030,.0973)); p+=dot(p,p.yxz+33.33); return fract((p.x+p.y)*p.z) ; }
float fxNoise(vec3 p){
  vec3 i=floor(p),f=fract(p); f=f*f*f*(f*(f*6.0-15.0)+10.0);
  return mix(mix(mix(fxHash(i),fxHash(i+vec3(1,0,0)),f.x),mix(fxHash(i+vec3(0,1,0)),fxHash(i+vec3(1,1,0)),f.x),f.y),
             mix(mix(fxHash(i+vec3(0,0,1)),fxHash(i+vec3(1,0,1)),f.x),mix(fxHash(i+vec3(0,1,1)),fxHash(i+vec3(1,1,1)),f.x),f.y),f.z) ;
}
float fxFbm(vec3 p){ return fxNoise(p)*0.5+fxNoise(p*2.03+7.1)*0.27+fxNoise(p*4.11+3.7)*0.15+fxNoise(p*8.2+1.3)*0.08 ; }
// Opaque procedural surfaces opt in through bands 5/6/7: paint, metal,
// rubber. UV.y is roughness and UV2 is face-local metres, so grain stays
// attached to an animated lid. Return albedo gain and roughness variation.
vec2 solidSurfaceDetail(float kind){
#ifdef NY_SMALL_RASTER_SHADE
  // The small raster dispatcher admits ordinary untextured mesh materials,
  // not tagged effect buffers; it has no UV2 derivative contract.
  return vec2(1.0,0.0);
#else
  vec2 uv=vUV2;
  float footprint=max(length(dFdx(uv)),length(dFdy(uv)));
  float coating=(fxNoise(vec3(uv*11.3,kind*7.17))-.5)*(1.0-smoothstep(.35,1.0,footprint*11.3));
  float grain=(fxNoise(vec3(uv*137.0,kind*11.31+3.7))-.5)*(1.0-smoothstep(.30,.85,footprint*137.0));
  if(kind<5.5){ return vec2(1.0+.055*coating+.025*grain,.045*coating+.055*grain); }
  if(kind<6.5){ return vec2(1.0+.025*coating+.018*grain,.055*coating+.070*grain); }
  return vec2(1.0+.045*coating+.045*grain,.020*coating+.035*grain);
#endif
}
#if !defined(NY_LIT_FAST) && !defined(NY_SMALL_RASTER_SHADE)
#include "portal.glsl"
// ---- Effects hall (viewer/museum/effectshall.ny), kinds 16 and up.
// Cards carry their own frame: vNormal points from the card's centre to the
// eye, vUV2 holds the clock and the eye's distance in card radii, vUV.y the
// place on the card plus eight times a variant. With that a flat card can
// trace a whole solid, lit and turning, without knowing the world's scale.
float hallSq(float x){ return x*x ; }
vec2 hallTurn(vec2 p,float a){ float c=cos(a),s=sin(a); return vec2(c*p.x-s*p.y,s*p.x+c*p.y) ; }
// Hexagons one unit wide: offset from the nearest centre, and its cell.
vec4 hallHex(vec2 p){
  const vec2 s=vec2(1.0,1.7320508);
  vec4 c=floor(vec4(p,p-vec2(0.5,1.0))/s.xyxy)+0.5;
  vec4 h=vec4(p-c.xy*s,p-(c.zw+0.5)*s);
  return dot(h.xy,h.xy)<dot(h.zw,h.zw) ? vec4(h.xy,c.xy) : vec4(h.zw,c.zw+0.5) ;
}
float hallHexEdge(vec2 h){ h=abs(h); return 0.5-max(dot(h,vec2(0.5,0.8660254)),h.x) ; }
// A photographer's room to reflect: dim walls, one large softbox above the
// visitor's left shoulder and a cool strip on the right.
vec3 hallRoom(vec3 d,float soft,float face){
  d.xz*=face;
  vec3 c=mix(vec3(0.030,0.034,0.048),vec3(0.26,0.31,0.40),smoothstep(-0.9,1.1,d.y+0.25*d.z));
  vec3 k=normalize(vec3(-0.55,0.75,0.62)),kx=normalize(cross(vec3(0,1,0),k)),ky=cross(k,kx);
  float kd=dot(d,k);
  vec2 a=vec2(dot(d,kx),dot(d,ky))/max(kd,0.05);
  float box=kd>0.05 ? smoothstep(-soft,soft,0.46-max(abs(a.x)*0.72,abs(a.y))) : 0.0;
  vec3 j=normalize(vec3(0.92,0.16,0.42)); vec3 jx=normalize(cross(vec3(0,1,0),j)),jy=cross(j,jx); float jd=dot(d,j);
  vec2 e=vec2(dot(d,jx),dot(d,jy))/max(jd,0.05);
  float strip=jd>0.05 ? smoothstep(-soft,soft,0.13-abs(e.x))*smoothstep(-soft,soft,0.72-abs(e.y)) : 0.0;
  return c+box*vec3(1.35,1.28,1.16)+strip*vec3(0.42,0.62,0.95) ;
}
float hallBlend(float a,float b,float k){ float h=clamp(0.5+0.5*(b-a)/k,0.0,1.0); return mix(b,a,h)-k*h*(1.0-h) ; }
float hallLand(vec2 p){ return 0.13*sin(p.x*4.1+0.6)*cos(p.y*3.3)+0.07*sin(p.x*7.7-p.y*6.1)+0.035*cos(p.y*13.0+p.x*3.0) ; }
// Distance and material of the solid a card shows, in card radii.
vec2 hallSolid(vec3 p,int shape,float t){
  if(shape==0){
    // Rocket: a round hull, three swept fins, a bell and a porthole.
    vec3 r=vec3(0.27,0.86,0.27);
    vec3 q=p-vec3(0.0,0.02,0.0);
    float k0=length(q/r),k1=length(q/(r*r));
    float hull=max(k0*(k0-1.0)/max(k1,1e-3),-(p.y+0.52));
    float a=atan(p.z,p.x),part=2.0943951; a=mod(a+0.5*part,part)-0.5*part;
    vec2 f=length(p.xz)*vec2(cos(a),sin(a));
    float fin=max(max(abs(f.y)-0.018,f.x-0.50),max(p.y+0.10+(f.x-0.2)*1.15,-(p.y+0.80-(0.50-f.x)*0.55)))*0.7;
    float bell=max(length(p.xz)-0.11-0.10*clamp(-(p.y+0.52)*4.0,0.0,1.0),abs(p.y+0.60)-0.09);
    vec3 w=p-vec3(0.0,0.24,0.235);
    float port=length(vec2(length(w.xy)-0.085,w.z))-0.022;
    float d=min(min(hull,fin),min(bell,port));
    return vec2(d,d==port ? 2.0 : (d==fin ? 1.0 : 0.0)) ;
  }
  if(shape==1){
    // Urn: one turned profile, two handles.
    float y=p.y,r=length(p.xz);
    float w=0.13+0.33*exp(-hallSq((y-0.10)/0.34))+0.16*exp(-hallSq((y+0.78)/0.16))+0.13*exp(-hallSq((y-0.80)/0.12));
    float d=max((r-w)*0.62,abs(y)-0.78);
    vec2 h=vec2(length(vec2(abs(p.x)-0.27,y-0.47))-0.17,p.z);
    d=min(d,max(length(h)-0.032,0.17-abs(p.x)));
    return vec2(abs(d)-0.012,0.0) ;
  }
  if(shape==2){ return vec2(abs(length(vec2(length(p.xz)-0.62,p.y))-0.27)-0.012,0.0) ; }
  if(shape==3){
    // Toon slime: four drops that never quite part.
    float d=length(p-vec3(0.0,-0.18+0.03*sin(t*2.0),0.0))-0.46;
    d=hallBlend(d,length(p-vec3(0.44*cos(t*0.9),0.25+0.22*sin(t*1.3),0.40*sin(t*0.9)))-0.23,0.22);
    d=hallBlend(d,length(p-vec3(-0.42*sin(t*0.7),0.38+0.20*cos(t*1.1),-0.38*cos(t*0.7)))-0.20,0.22);
    d=hallBlend(d,length(p-vec3(0.10*sin(t),0.62+0.16*sin(t*1.7),0.1))-0.14,0.20);
    return vec2(d,0.0) ;
  }
  if(shape==4){
    // Gear: ten teeth, a hub and five windows.
    float r=length(p.xy),a=atan(p.y,p.x)+t*0.35;
    float d=max(r-0.70-0.08*clamp(cos(a*10.0)*3.0,-1.0,1.0),abs(p.z)-0.14);
    float b=mod(a+0.6283185,1.2566371)-0.6283185;
    d=max(d,0.115-length(r*vec2(cos(b),sin(b))-vec2(0.44,0.0)));
    d=min(d,max(r-0.26,abs(p.z)-0.34));
    d=max(d,(r+abs(p.z)-0.80)*0.7071);
    return vec2(max(d,0.11-r)*0.8,0.0) ;
  }
  if(shape==5){
    // Inside the snow globe: a drift, a tree and a cabin.
    float g=max(p.y+0.40-0.05*sin(p.x*4.0+1.0)*cos(p.z*3.0),length(p)-0.93);
    vec3 q=p-vec3(-0.27,-0.36,0.02);
    float r=length(q.xz),tree=1.0;
    for(int i=0;i<3;i++){
      float h=q.y-0.10-0.20*float(i),w=0.30-0.07*float(i);
      tree=min(tree,max((r-w*(1.0-h/0.32))*0.72,-h));
    }
    tree=min(tree,max(r-0.045,abs(q.y)-0.14));
    vec3 c=p-vec3(0.30,-0.27,-0.05); c.xz=hallTurn(c.xz,0.45);
    vec3 e=abs(c)-vec3(0.19,0.13,0.15);
    float wall=length(max(e,0.0))+min(max(e.x,max(e.y,e.z)),0.0);
    float roof=max(max(abs(c.z)*0.62+(c.y-0.32)*0.78,-(c.y-0.11)),abs(c.x)-0.235);
    float d=min(min(g,tree),min(wall,roof));
    return vec2(d,d==g ? 0.0 : (d==tree ? 1.0 : (d==wall ? 2.0 : 3.0))) ;
  }
  if(shape==6){
    float g=(p.y+0.06-hallLand(p.xz))*0.66;
    return vec2(max(g,max(length(p.xz)-0.98,-0.36-p.y)),0.0) ;
  }
  // Ice: seven six-sided crystals leaning out of one root.
  float d=9.0,id=0.0;
  for(int i=0;i<7;i++){
    float k=float(i),a=k*2.399+0.4,lean=i==0 ? 0.03 : 0.46+0.26*fract(k*0.618);
    vec3 q=p+vec3(0.0,0.86,0.0);
    q.xz=hallTurn(q.xz,a); q.xy=hallTurn(q.xy,lean); q.xz=hallTurn(q.xz,k*1.3);
    float h=i==0 ? 1.50 : 0.80+0.40*fract(k*0.387),w=(i==0 ? 0.19 : 0.105+0.05*fract(k*0.73));
    vec2 b=abs(q.xz);
    float hex=max(b.x*0.8660254+b.y*0.5,b.y);
    float c=max(hex-w*(0.80+0.20*q.y/h),max((q.y-h)*0.50+(hex-0.0)*0.85,-q.y));
    if(c<d){ d=c ; id=k ; }
  }
  return vec2(d*0.9,id) ;
}
// Where the shell of an exhibit is missing: burnt away, or not yet scanned.
float hallCut(float t){ return 0.5-0.62*cos(t*0.62) ; }
float hallScan(float t){ return 1.05*sin(t*0.55) ; }
vec2 hallWires(vec3 p){
  // Distance to the nearest wire each way round the torus.
  float u=atan(p.z,p.x),v=atan(p.y,length(p.xz)-0.62);
  vec2 g=abs(fract(vec2(u*24.0,v*12.0)/6.2831853)-0.5);
  return (0.5-g)*vec2(6.2831853*length(p.xz)/24.0,6.2831853*0.27/12.0) ;
}
vec4 hallTrace(vec4 tint,vec2 p,int variant,vec3 F,vec3 R,vec3 U,float t,float D){
  int shape=variant/2;
  float face=(variant&1)==1 ? -1.0 : 1.0,px=max(fwidth(p.x),1e-4);
  vec3 ro=F*D,rd=normalize(R*p.x+U*p.y-ro);
  // The solid turns, so the ray turns the other way.
  float spin=shape==0 ? t*0.7 : (shape==1 ? t*0.35 : (shape==2 ? t*0.4 : (shape==4 ? 0.70*face+0.25*sin(t*0.4) : (shape==5 ? 0.25*sin(t*0.3) : (shape==7 ? t*0.18 : 0.0)))));
  float tip=shape==2 ? 0.62*face : (shape==6 ? -0.46*face : 0.0);
  if(shape==0){
    // The picture tears for a moment now and then.
    float slot=floor(t*9.0),row=floor(p.y*14.0);
    if(fxHash(vec3(slot,3.1,7.7))>0.90) ro+=R*(fxHash(vec3(row,slot,1.3))-0.5)*0.07;
  }
  vec3 o=ro,d=rd;
  o.yz=hallTurn(o.yz,tip); d.yz=hallTurn(d.yz,tip);
  o.xz=hallTurn(o.xz,spin); d.xz=hallTurn(d.xz,spin);
  float b=dot(o,d),disc=b*b-dot(o,o)+1.16;
  if(disc<=0.0) return vec4(0.0);
  float s=max(-b-sqrt(disc),0.0),end=-b+sqrt(disc),edge=9.0,scan=hallScan(t),cut=hallCut(t),wireGlow=0.0;
  vec2 hit=vec2(1.0,0.0); vec3 q=o; bool found=false,inside=false;
  for(int i=0;i<96;i++){
    q=o+d*s; hit=hallSolid(q,shape,t);
    if(hit.x<0.0016){
      // A shell with holes: step through what is not there.
      bool gone=false;
      if(shape==1) gone=fxNoise(q*4.3)*0.7+fxNoise(q*11.0)*0.3<cut;
      if(shape==2 && q.y*0.81+q.z*0.0>scan*0.33){
        vec2 w=hallWires(q);
        gone=min(w.x,w.y)>max(0.0065,px*0.8);
      }
      if(!gone){ found=true; break; }
      inside=true; s+=0.045; continue;
    }
    edge=min(edge,hit.x);
    // Short steps near an inked solid, or its outline wobbles.
    s+=max((shape==3 || shape==4) && hit.x<0.10 ? min(hit.x,0.022) : hit.x,0.0012);
    if(s>end) break;
  }
  if(!found){
    if(shape==0){ return vec4(tint.rgb,0.10*exp(-edge*16.0)) ; }
    if(shape==3 || shape==4){ return vec4(0.02,0.02,0.03,smoothstep(0.034+px,0.034-px,edge)) ; }
    return vec4(0.0) ;
  }
  vec2 e=vec2(1.0,-1.0)*0.0018;
  vec3 n=normalize(e.xyy*hallSolid(q+e.xyy,shape,t).x+e.yyx*hallSolid(q+e.yyx,shape,t).x+e.yxy*hallSolid(q+e.yxy,shape,t).x+e.xxx*hallSolid(q+e.xxx,shape,t).x);
  vec3 N=n; N.xz=hallTurn(N.xz,-spin); N.yz=hallTurn(N.yz,-tip);
  if(dot(N,rd)>0.0) N=-N;
  float ndv=clamp(-dot(N,rd),0.0,1.0),rim=pow(1.0-ndv,2.5);
  vec3 L=normalize(vec3(-0.55*face,0.75,0.62*face)),H=normalize(L-rd),ref=reflect(rd,N);
  float ndl=dot(N,L),spec=pow(clamp(dot(N,H),0.0,1.0),60.0);
  if(shape==0){
    float lines=0.76+0.24*sin((dot(q,vec3(0,1,0))*46.0-t*5.0)*1.6);
    float sweep=exp(-hallSq((fract(t*0.22)*2.6-1.3-q.y)*7.0));
    float flick=0.90+0.10*sin(t*31.0)*sin(t*17.0);
    vec3 c=tint.rgb*(0.72+0.60*clamp(ndl,0.0,1.0)+(hit.y>0.5 ? 0.25 : 0.0))+vec3(0.55,0.85,1.0)*(rim*0.95+sweep*0.7);
    return vec4(c,clamp((0.42+0.75*rim+0.5*sweep)*lines*flick+(hit.y>1.5 ? 0.35 : 0.0),0.0,1.0)*tint.a) ;
  }
  if(shape==1){
    float noise=fxNoise(q*4.3)*0.7+fxNoise(q*11.0)*0.3,near=noise-cut;
    // Glazed clay with two painted bands and a key pattern.
    float band=smoothstep(0.012,0.004,abs(abs(q.y-0.10)-0.20)-0.012);
    float key=step(0.5,fract(atan(q.z,q.x)*3.8197186))*step(abs(q.y-0.10),0.10);
    vec3 clay=mix(tint.rgb,vec3(0.055,0.050,0.060),max(band,key*0.92));
    vec3 c=clay*(0.20+0.95*clamp(ndl*0.6+0.4,0.0,1.0))+hallRoom(ref,0.12,face)*(0.05+0.55*rim);
    if(inside) c*=0.45;
    float fire=exp(-max(near,0.0)*26.0)*smoothstep(-0.10,0.02,cut);
    c=mix(c,vec3(0.05,0.02,0.02),smoothstep(0.16,0.06,near)*0.8*smoothstep(-0.10,0.02,cut));
    c+=vec3(1.7,0.55,0.10)*fire+vec3(0.9,0.8,0.5)*exp(-max(near,0.0)*70.0)*step(0.0,cut);
    return vec4(c,1.0) ;
  }
  if(shape==2){
    float line=q.y*0.81-scan*0.33;
    float glow=exp(-abs(line)*26.0);
    if(line>0.0){
      vec3 c=tint.rgb*(inside ? 0.40 : 1.0)+vec3(0.75,1.0,0.9)*glow;
      return vec4(c,1.0) ;
    }
    vec2 w=hallWires(q);
    vec3 base=vec3(0.20,0.22,0.27)*(0.25+0.80*clamp(ndl*0.65+0.35,0.0,1.0))+hallRoom(ref,0.06,face)*(0.22+0.60*rim);
    base=mix(base,tint.rgb*1.05,0.72*smoothstep(0.010,0.004,min(w.x,w.y)));
    if(inside) base*=0.5;
    return vec4(base+tint.rgb*glow*1.2,1.0) ;
  }
  if(shape==3){
    // Three flat tones, a drawn highlight and a rim on the lit side.
    float tone=ndl*0.5+0.5; float aa=fwidth(tone)+0.004;
    vec3 c=mix(tint.rgb*vec3(0.36,0.34,0.62),tint.rgb*vec3(0.72,0.74,0.90),smoothstep(0.40-aa,0.40+aa,tone));
    c=mix(c,min(tint.rgb*1.10+0.04,1.0),smoothstep(0.62-aa,0.62+aa,tone));
    float sp=clamp(dot(N,H),0.0,1.0),sa=fwidth(sp)+0.002;
    c=mix(c,vec3(1.0),smoothstep(0.965-sa,0.965+sa,sp));
    float r=(1.0-ndv)*smoothstep(-0.2,0.6,ndl),ra=fwidth(r)+0.01;
    c=mix(c,vec3(1.0,0.98,0.88),0.85*smoothstep(0.62-ra,0.62+ra,r));
    return vec4(c,1.0) ;
  }
  if(shape==4){
    // Gooch: light turns the paint warm, shade turns it cool, never black.
    float k=0.5+0.5*ndl;
    vec3 c=mix(vec3(0.10,0.16,0.52)+0.22*tint.rgb,vec3(0.62,0.42,0.12)+0.48*tint.rgb,k);
    c=mix(c,vec3(0.02,0.02,0.03),smoothstep(0.24,0.10,ndv)*0.9);
    return vec4(c+vec3(0.9)*spec,1.0) ;
  }
  if(shape==5){
    vec3 c=vec3(0.86,0.92,1.0);
    if(hit.y==1.0) c=mix(vec3(0.05,0.24,0.15),vec3(0.95,0.98,1.0),smoothstep(0.35,0.75,n.y+0.5*fxNoise(q*18.0)-0.2));
    if(hit.y==2.0){
      vec3 w=q-vec3(0.30,-0.27,-0.05); w.xz=hallTurn(w.xz,0.45);
      c=vec3(0.36,0.20,0.12)*(0.85+0.15*step(0.3,fract(w.y*18.0)));
      vec2 pane=abs(vec2(abs(w.x)-0.09,w.y-0.01));
      if(abs(w.z)>0.14 && max(pane.x,pane.y)<0.045) return vec4(1.0,0.80,0.36,1.0);
    }
    if(hit.y==3.0) c=vec3(0.93,0.97,1.0);
    c*=vec3(0.30,0.36,0.50)+vec3(0.86,0.80,0.70)*clamp(ndl*0.75+0.25,0.0,1.0);
    vec3 warm=q-vec3(0.30,-0.27,0.14);
    c+=vec3(1.0,0.62,0.22)*0.10/(0.10+9.0*dot(warm,warm));
    // The glass over it: a faint skin and the softbox.
    float gb=dot(ro,rd); vec3 gn=normalize(ro+rd*(-gb-sqrt(max(gb*gb-dot(ro,ro)+1.0,0.0))));
    float gf=pow(1.0-clamp(-dot(gn,rd),0.0,1.0),4.0);
    return vec4(c+hallRoom(reflect(rd,gn),0.03,face)*(0.04+0.6*gf),1.0) ;
  }
  if(shape==6){
    // A dark survey map, contour lines, and the ping that lights it.
    float h=q.y,r=length(q.xz),ring=fract(t*0.34)*1.5;
    float line=abs(fract(h*18.0)-0.5),la=fwidth(h*18.0)+0.02;
    float contour=smoothstep(0.42-la,0.48,line);
    float age=ring-r,ping=exp(-hallSq(age*26.0))+(age>0.0 ? 0.55*exp(-age*4.5) : 0.0);
    ping*=1.0-smoothstep(1.0,1.5,ring);
    vec2 g=abs(fract(q.xz*6.0)-0.5);
    vec3 c=tint.rgb*(0.035+0.05*clamp(ndl,0.0,1.0)+contour*0.24+smoothstep(0.47,0.5,max(g.x,g.y))*0.05);
    c+=tint.rgb*ping*(0.55+1.3*contour)+vec3(0.7,1.0,0.9)*exp(-hallSq(age*40.0))*(1.0-smoothstep(0.9,1.4,ring));
    if(r>0.972 || q.y<-0.34) c=tint.rgb*(0.10+0.25*smoothstep(0.985,0.972,r));
    return vec4(c,1.0) ;
  }
  // Ice: light bent through it, frost in the bulk, sharp bright edges.
  vec3 bend=refract(rd,N,1.0/1.31);
  float frost=fxNoise(q*9.0+hit.y*3.0)*0.6+fxNoise(q*23.0)*0.4,deep=smoothstep(-0.95,0.55,q.y);
  vec3 c=mix(vec3(0.03,0.16,0.40),vec3(0.42,0.78,0.98),deep)*(0.42+0.5*frost);
  c+=hallRoom(bend,0.16,face)*vec3(0.30,0.48,0.62);
  c+=hallRoom(ref,0.03,face)*(0.08+0.92*pow(1.0-ndv,5.0));
  c+=vec3(0.75,0.93,1.0)*smoothstep(0.62,0.80,frost)*0.30;
  float glint=pow(fxNoise(q*46.0+rd*9.0),14.0);
  return vec4(c+vec3(1.0)*glint*6.0+tint.rgb*0.05,1.0) ;
}
vec4 hallBall(vec4 tint,vec2 p,int variant,vec3 F,vec3 R,vec3 U,float t,float D){
  // One sphere, one light rig: only the material changes along the row.
  int m=variant/2; float face=(variant&1)==1 ? -1.0 : 1.0,px=max(fwidth(p.x),1e-4);
  vec3 ro=F*D,rd=normalize(R*p.x+U*p.y-ro);
  float size=m==5 ? 0.80 : 0.92,b=dot(ro,rd),c0=dot(ro,ro),disc=b*b-c0+size*size;
  vec3 L=normalize(vec3(-0.55*face,0.75,0.62*face));
  if(m==5){
    // Fur: shells from the tips inward. A strand is a cell whose hair is
    // still that long; gravity combs the tips down.
    vec4 sum=vec4(0.0);
    for(int i=0;i<22;i++){
      float h=1.0-float(i)/21.0,r=mix(0.72,0.99,h),dd=b*b-c0+r*r;
      if(dd<=0.0) continue;
      vec3 q=(ro+rd*(-b-sqrt(dd)))/r;
      vec3 k=normalize(q+vec3(0.10*sin(t*1.3+q.x*4.0),-0.34,0.05*cos(t*1.1))*h*h);
      vec2 uv=abs(k.y)>0.8 ? k.xz*1.0+vec2(7.0,3.0)*sign(k.y) : vec2(atan(k.z,k.x)*0.72,k.y);
      vec2 g=uv*36.0,cell=floor(g); g=fract(g)-0.5;
      float hair=fxHash(vec3(cell,2.3));
      float wide=0.44*(1.0-h*0.80)*step(h,0.35+0.65*hair),cover=smoothstep(wide+0.10,wide-0.10,length(g+0.25*(vec2(hair,fract(hair*17.0))-0.5)))*step(0.001,wide);
      // Far off a strand is thinner than a pixel: use its average instead.
      cover=mix(cover,(1.0-h*h)*0.75,smoothstep(0.25,0.75,px*36.0));
      float stripe=smoothstep(0.52,0.60,fxNoise(k*vec3(2.6,5.2,2.6)+4.0));
      vec3 c=mix(tint.rgb,vec3(0.16,0.085,0.055),stripe)*mix(0.16,1.25,h)*(0.45+0.95*clamp(dot(q,L)*0.6+0.4,0.0,1.0));
      c+=vec3(1.0,0.80,0.55)*pow(1.0-clamp(-dot(q,rd),0.0,1.0),3.0)*h*0.45;
      cover*=smoothstep(0.0,0.06,dd);
      if(i==21) cover=smoothstep(0.0,px*2.0,sqrt(dd));
      sum+=vec4(c,1.0)*cover*(1.0-sum.a);
      if(sum.a>0.97) break;
    }
    return vec4(sum.rgb/max(sum.a,1e-3),sum.a) ;
  }
  if(disc<=0.0) return vec4(0.0);
  float cover=clamp(sqrt(disc)/sqrt(max(px*3.0*size,1e-4)),0.0,1.0);
  vec3 N=(ro+rd*(-b-sqrt(disc)))/size,q=N,ref=reflect(rd,N),H=normalize(L-rd);
  float ndv=clamp(-dot(N,rd),0.0,1.0),ndl=dot(N,L),wrap=clamp(ndl*0.5+0.5,0.0,1.0),fres=pow(1.0-ndv,5.0);
  vec3 c=vec3(0.0);
  if(m==0){
    // Soap film: the path through the film picks which colours cancel.
    float thick=430.0+190.0*N.y+90.0*fxFbm(q*2.2+vec3(0.0,-t*0.10,t*0.05));
    float path=2.0*thick*sqrt(1.0-(1.0-ndv*ndv)/1.77);
    vec3 film=0.5-0.5*cos(6.2831853*path/vec3(650.0,535.0,440.0));
    c=film*(hallRoom(ref,0.05,face)*1.05+0.10+0.55*fres)+vec3(0.012);
  } else if(m==1){
    // Velvet: dark face on, bright where fibres lie across the view.
    float fib=0.35+0.65*(fxNoise(q*70.0)*0.6+fxNoise(q*26.0)*0.4);
    float sheen=pow(1.0-ndv,2.2)*(0.25+0.95*wrap)+0.22*pow(clamp(1.0-abs(ndl-0.15),0.0,1.0),6.0);
    c=tint.rgb*(0.26+0.62*wrap*wrap)*(0.65+0.5*fib)+mix(tint.rgb,vec3(1.0,0.72,0.78),0.50)*sheen*(0.75+0.6*fib);
  } else if(m==2){
    // Turned metal: highlights stretch across the lathe lines.
    vec3 T=normalize(cross(vec3(0,1,0),N)+vec3(1e-4,0,0)),B=cross(N,T);
    float line=fxNoise(vec3(q.y*95.0,1.0,2.0))*0.6+fxNoise(vec3(q.y*240.0,5.0,atan(q.z,q.x)*2.0))*0.4;
    for(int i=-3;i<=3;i++){
      vec3 n=normalize(N+B*(float(i)*0.15+(line-0.5)*0.22));
      c+=hallRoom(reflect(rd,n),0.10,face)/7.0;
    }
    float th=dot(B,H);
    c=tint.rgb*(c*1.6+0.09)*(0.72+0.5*line)+tint.rgb*0.55*exp(-hallSq(th/0.42))*pow(clamp(1.0-abs(dot(T,H)),0.0,1.0),18.0);
  } else if(m==3){
    // Car paint: deep colour, flakes that fire one by one, clear lacquer.
    vec3 cell=floor(q*62.0),r=vec3(fxHash(cell),fxHash(cell+7.0),fxHash(cell+13.0))-0.5;
    float flake=pow(clamp(dot(normalize(N+r*0.55),H),0.0,1.0),70.0);
    vec3 deep=mix(tint.rgb*0.16,tint.rgb,pow(ndv,1.6));
    c=deep*(0.26+1.05*wrap*wrap)+(tint.rgb*0.6+0.4)*flake*0.9;
    vec3 room=hallRoom(ref,0.018,face);
    c+=room*(0.075+0.925*fres)+max(room-0.60,0.0)*0.85;
  } else if(m==4){
    // Jade: light enters, wanders and leaves somewhere else.
    float vein=fxFbm(q*vec3(3.0,4.6,3.0)+fxFbm(q*5.0)*2.2),back=hallSq(clamp(dot(rd,L)*0.5+0.5,0.0,1.0));
    vec3 body=mix(tint.rgb*0.55,vec3(0.66,0.90,0.66),smoothstep(0.30,0.80,vein)*0.75);
    float thin=pow(1.0-ndv,1.6);
    c=body*(0.30+0.66*pow(clamp(ndl*0.42+0.58,0.0,1.0),1.5))+vec3(0.36,0.86,0.40)*thin*(0.20+0.55*back+0.25*wrap);
    vec3 room=hallRoom(ref,0.05,face);
    c+=room*(0.05+0.9*fres)+max(room-0.60,0.0)*0.42;
  } else {
    // MatCap: no lights at all, the normal looks its colour up in a picture.
    vec2 v=vec2(dot(N,R),dot(N,U));
    float r=length(v),ang=atan(v.y,v.x);
    c=mix(vec3(0.10,0.03,0.16),vec3(0.86,0.30,0.32),smoothstep(-0.9,0.55,v.y));
    c=mix(c,vec3(1.0,0.74,0.42),smoothstep(0.05,0.95,v.y+0.35*v.x));
    c+=vec3(1.0,0.95,0.86)*smoothstep(0.30,0.22,length((v-vec2(-0.34,0.44))*vec2(1.0,1.5)));
    c+=vec3(0.25,0.55,1.0)*smoothstep(0.72,0.98,r)*(0.35+0.65*smoothstep(0.2,-0.9,sin(ang+0.6)));
  }
  return vec4(c,cover) ;
}
vec4 hallHole(vec4 tint,vec2 p,vec3 F,vec3 R,vec3 U,float t,float D){
  // Rays bent toward the centre by h*h/r^5; the disc is met as often as the
  // ray crosses its plane, so its far side shows over and under the shadow.
  vec3 ro=F*D,rd=normalize(R*p.x+U*p.y-ro);
  ro.yz=hallTurn(ro.yz,0.20); rd.yz=hallTurn(rd.yz,0.20);
  ro.xy=hallTurn(ro.xy,0.16); rd.xy=hallTurn(rd.xy,0.16);
  float b=dot(ro,rd),disc=b*b-dot(ro,ro)+1.21;
  if(disc<=0.0) return vec4(0.0);
  vec3 q=ro+rd*(-b-sqrt(disc)),v=rd,h=cross(q,v);
  float h2=dot(h,h),shade=1.0; vec4 sum=vec4(0.0); bool lost=false;
  const float RS=0.150;
  for(int i=0;i<64;i++){
    float r=length(q);
    if(r<RS){ lost=true; break; }
    if(r>1.12 && dot(q,v)>0.0) break;
    float s=clamp(r*0.11,0.012,0.075);
    v+=-1.5*RS*h2*q/pow(r,5.0)*s;
    vec3 n=q+v*s;
    if(n.y*q.y<0.0){
      vec3 x=mix(q,n,q.y/(q.y-n.y)); float k=length(x.xz);
      if(k>0.36 && k<1.0){
        float a=atan(x.z,x.x),turn=a+t*0.85/pow(k,1.5);
        float gas=fxNoise(vec3(cos(turn)*k*2.6,sin(turn)*k*2.6,k*13.0))*0.55+fxNoise(vec3(k*34.0,cos(turn)*2.0,sin(turn)*2.0))*0.45;
        float body=smoothstep(0.36,0.43,k)*smoothstep(1.0,0.55,k)*(0.35+1.25*gas);
        // The side that comes toward you is brighter.
        float beam=1.0+0.62*dot(normalize(vec3(x.z,0.0,-x.x)),normalize(v));
        vec3 hot=mix(vec3(1.0,0.92,0.80),mix(tint.rgb,vec3(0.72,0.13,0.05),smoothstep(0.62,0.95,k)),smoothstep(0.38,0.66,k));
        float al=clamp(body*0.95,0.0,1.0);
        sum.rgb+=hot*beam*beam*1.25*al*shade; shade*=1.0-al*0.75;
        sum.a=1.0-shade;
      }
    }
    q=n;
  }
  float alpha=lost ? 1.0 : sum.a;
  return vec4(lost ? sum.rgb : sum.rgb/max(alpha,0.02),alpha) ;
}
vec4 hallShield(vec4 tint,vec2 p,float face,vec3 F,vec3 R,vec3 U,float t,float D){
  vec3 ro=F*D,rd=normalize(R*p.x+U*p.y-ro);
  float b=dot(ro,rd),disc=b*b-dot(ro,ro)+0.9216,px=max(fwidth(p.x),1e-4);
  if(disc<=0.0) return vec4(0.0);
  float slot=floor(t/1.7),age=t-slot*1.7;
  // The same hit point the hall's bolt flies to.
  vec3 at=normalize(vec3(sin(slot*2.4),0.55*cos(slot*1.7),1.15*face));
  float light=0.0,white=0.0;
  for(int i=0;i<2;i++){
    vec3 n=(ro+rd*(-b+(i==0 ? -1.0 : 1.0)*sqrt(disc)))/0.96;
    float near=i==0 ? 1.0 : 0.35;
    // Hexagons laid out from the visitor's side, widening gently outward.
    vec2 g=n.xy/(1.0+abs(n.z))*8.5;
    vec4 h=hallHex(g); float e=hallHexEdge(h.xy),w=px*9.0;
    float edge=smoothstep(0.055+w,0.015,e);
    float a=acos(clamp(dot(n,at),-1.0,1.0)),wave=exp(-hallSq((a-age*1.9)*7.0))*exp(-age*1.6);
    float cell=fxHash(vec3(h.zw,slot)),spark=exp(-a*3.2)*exp(-age*2.4);
    float idle=0.5+0.5*sin(t*1.4+fxHash(vec3(h.zw,1.0))*6.283);
    float rim=pow(1.0-abs(dot(n,rd)),2.6);
    light+=near*(edge*(0.16+0.42*rim+1.4*wave+1.2*spark)+rim*0.55+0.05*idle*(1.0-edge)+wave*0.55+spark*step(0.35,cell)*0.75);
    white+=near*(spark*edge+wave*edge*0.7);
  }
  float fade=smoothstep(0.0,0.05,disc);
  return vec4(tint.rgb*0.9+vec3(0.75,0.95,1.0)*clamp(white,0.0,1.0),clamp(light,0.0,1.0)*tint.a*fade) ;
}
vec4 hallPane(int kind,vec4 tint,vec2 p,int variant,vec3 V,float face,float t){
  float px=max(fwidth(p.x),1e-4);
  // View ray in the pane's own frame: x along it, y up, z into the wall.
  vec3 d=vec3(-V.x*face,-V.y,max(V.z*face,0.02));
  if(kind==0){
    // Portal: a burning rim and a swirl whose layers lie at three depths.
    float r=length(p),a=atan(p.y,p.x);
    if(r>1.12) return vec4(0.0);
    float lick=fxFbm(vec3(cos(a)*2.6,sin(a)*2.6,t*0.9)+vec3(0.0,0.0,r*3.0)),rim=abs(r-0.90-0.05*(lick-0.5));
    float glow=exp(-rim*20.0)+0.55*exp(-rim*7.0)*lick*1.6;
    glow*=1.0-smoothstep(1.02,1.12,r);
    vec3 c=vec3(0.010,0.008,0.035);
    for(int i=0;i<3;i++){
      vec2 s=p+d.xy/d.z*(0.10+0.24*float(i)); float k=length(s);
      vec2 w=hallTurn(s,2.6/(k+0.35)-t*(0.55-0.12*float(i)));
      float n=fxFbm(vec3(w*(2.0+float(i)),float(i)*4.0+t*0.12));
      c+=mix(vec3(0.10,0.20,0.75),tint.rgb,float(i)*0.5)*pow(clamp(n*1.55-0.32,0.0,1.0),2.2)*(1.05-0.22*float(i));
      vec2 q=s*(9.0+3.0*float(i)),cell=floor(q); float h=fxHash(vec3(cell,float(i)));
      c+=vec3(0.9,0.95,1.0)*step(0.90,h)*smoothstep(0.16,0.02,length(fract(q)-0.5))*(0.5+0.5*sin(t*3.0+h*90.0));
    }
    c+=vec3(0.65,0.80,1.0)*0.16/(0.16+6.0*dot(p,p));
    float in_=smoothstep(0.90+px,0.90-px,r);
    vec3 fire=mix(vec3(1.0,0.42,0.08),vec3(1.0,0.93,0.70),clamp(glow*glow,0.0,1.0));
    return vec4(mix(c*in_,fire,clamp(glow,0.0,1.0)),max(in_,clamp(glow*1.2,0.0,1.0))) ;
  }
  if(kind==1){
    // Rooms behind flat glass: each pane casts the ray into its own box.
    vec2 g=vec2(p.x*1.5+1.5,p.y*1.5+1.5),cell=floor(g),u=fract(g)*2.0-1.0;
    float id=fxHash(vec3(cell,3.0)),deep=1.7;
    vec3 inv=1.0/vec3(abs(d.x)<1e-4 ? 1e-4 : d.x,abs(d.y)<1e-4 ? 1e-4 : d.y,d.z);
    vec3 far=vec3((sign(inv.x)-u.x)*inv.x,(sign(inv.y)-u.y)*inv.y,deep*inv.z);
    float s=min(far.x,min(far.y,far.z)); vec3 h=vec3(u,0.0)+d*s;
    vec3 wall=0.66+0.17*cos(vec3(0.0,2.1,4.2)+id*17.0),c;
    if(s==far.z){
      c=wall;
      vec2 f=abs(h.xy-vec2(0.35*(id-0.5),0.20)); // a picture on the far wall
      if(max(f.x*0.8,f.y)<0.36) c=max(f.x*0.8,f.y)>0.31 ? vec3(0.10,0.07,0.05) : mix(0.62+0.30*cos(vec3(0.3,1.0,2.0)+id*40.0),vec3(0.16,0.18,0.24),smoothstep(-0.02,0.02,0.10*sin(h.x*9.0+id*30.0)+0.12-h.y));
    } else if(s==far.y){ c=h.y<0.0 ? vec3(0.34,0.22,0.14)*(0.7+0.3*step(0.12,fract(h.x*3.0))) : vec3(0.72,0.71,0.68) ; }
    else { c=wall*0.78 ; if(abs(h.z-0.9)<0.42 && h.y<0.35 && h.y>-0.95) c=vec3(0.20,0.13,0.09)*(0.6+0.8*step(0.1,fract(h.y*3.2))); }
    // A lamp, on or off room by room, and one figure passing the back wall.
    float on=step(0.22,fract(id*7.3+floor(t*0.12+id*5.0)*0.37));
    vec3 lamp=vec3(0.0,0.92,0.85)-h; c*=mix(vec3(0.16,0.21,0.36),vec3(1.0,0.82,0.58)*1.9/(0.75+dot(lamp,lamp)*0.75),on);
    float who=sin(t*0.35+id*30.0)*2.2,sd=1.25/d.z; vec2 b=u+d.xy*sd-vec2(who,0.0);
    if(sd<s && (length((b-vec2(0.0,0.02))*vec2(1.0,0.9))<0.15 || (abs(b.x)<0.21-0.10*max(b.y+0.35,0.0) && b.y<-0.12))) c=mix(vec3(0.02,0.025,0.04),c*0.25,0.3);
    vec2 bar=abs(u); float frame=smoothstep(0.90-px*3.0,0.90+px*3.0,max(bar.x,bar.y));
    vec3 ref=hallRoom(vec3(d.x*face,d.y,-d.z*-face),0.05,face)*(0.05+0.5*pow(1.0-clamp(V.z*face,0.0,1.0),4.0));
    return vec4(mix(c+ref,vec3(0.10,0.105,0.12),frame),1.0) ;
  }
  // Relief: hexagonal blocks that rise and sink, found by walking the ray.
  vec3 at=vec3(p,0.0),st=d/d.z*0.36/36.0; float h=0.0,tone=0.0; vec4 cell=vec4(0.0);
  st.xy=clamp(st.xy,vec2(-0.06),vec2(0.06));
  for(int i=0;i<=36;i++){
    cell=hallHex(at.xy*5.0);
    h=0.5+0.5*sin(t*0.8+fxHash(vec3(cell.zw,2.0))*6.283+length(cell.zw)*0.8);
    h=0.36*(1.0-h*smoothstep(0.035,0.075,hallHexEdge(cell.xy))*0.92);
    if(at.z>=h) break;
    at+=st;
  }
  float e=hallHexEdge(cell.xy),top=smoothstep(0.075,0.10,e),lift=1.0-h/0.36;
  vec3 base=mix(vec3(0.05,0.07,0.12),tint.rgb,lift);
  tone=mix(0.22+0.25*clamp(dot(normalize(cell.xy+1e-4),vec2(-0.6,0.8)),0.0,1.0),0.42+0.70*lift,top);
  vec3 c=base*tone+vec3(1.0,0.55,0.18)*(1.0-top)*smoothstep(0.55,0.0,lift)*0.55;
  c+=vec3(0.9)*top*pow(clamp(dot(normalize(vec3(cell.xy*0.35,1.0)),normalize(vec3(-0.35,0.45,1.0)+vec3(-d.xy,0.0)*0.5)),0.0,1.0),40.0)*0.16*lift;
  return vec4(c,1.0) ;
}
float hallNoise2(vec3 p){ return fxNoise(p)*0.66+fxNoise(p*2.17+5.3)*0.34 ; }
// Fire, storm and cloud with real depth: the eye's ray walks through them.
// Lengths are in card radii, the origin is the card's centre.
vec4 hallVolume(vec4 tint,vec2 p,int kind,vec3 F,vec3 R,vec3 U,float t,float D){
  vec3 ro=F*D,rd=normalize(R*p.x+U*p.y-ro);
  float wide=kind==0 ? 0.46 : (kind==1 ? 0.74 : 1.0),b=dot(ro,rd),disc=b*b-dot(ro,ro)+1.0;
  if(disc<=0.0) return vec4(0.0);
  float s0=max(-b-sqrt(disc),0.0),s1=-b+sqrt(disc);
  // Keep to the upright cylinder round it.
  float qa=max(dot(rd.xz,rd.xz),1e-5),qb=dot(ro.xz,rd.xz),qd=qb*qb-qa*(dot(ro.xz,ro.xz)-wide*wide);
  if(qd<=0.0) return vec4(0.0);
  s0=max(s0,(-qb-sqrt(qd))/qa); s1=min(s1,(-qb+sqrt(qd))/qa);
  if(s1<=s0) return vec4(0.0);
  int steps=kind==2 ? 26 : (kind==0 ? 52 : 34);
  float ds=(s1-s0)/float(steps),jit=fract(52.9829189*fract(dot(gl_FragCoord.xy,vec2(0.06711056,0.00583715)))),al=0.0;
  vec3 sum=vec3(0.0);
  for(int i=0;i<steps;i++){
    vec3 q=ro+rd*(s0+(float(i)+jit)*ds),c=vec3(0.0); float dens=0.0;
    if(kind==0){
      // Hot gas: noise rises through the fire and drags the flame's own shape
      // with it, so tongues split, lean and tear off instead of flickering.
      float h=(q.y+0.80)/1.70;
      if(h<0.0 || h>1.0) continue;
      vec3 w=vec3(q.x*3.1,q.y*1.55-t*1.75,q.z*3.1);
      vec2 a=q.xz+(vec2(fxNoise(w),fxNoise(w+vec3(17.3,4.1,9.7)))-0.5)*(0.16+0.58*h)*smoothstep(0.0,0.12,h);
      float body=0.355*pow(1.0-h,0.80)*(0.62+0.38*smoothstep(0.0,0.16,h)),r=length(a);
      float n0=fxNoise(vec3(a.x*13.0,q.y*3.4-t*3.4,a.y*13.0+6.0)),n=0.14*(1.0-abs(2.0*n0-1.0))+0.90*fxNoise(vec3(a.x*8.5,q.y*2.6-t*2.9,a.y*8.5))*0.58+fxNoise(vec3(a.x*19.0,q.y*5.6-t*4.4,a.y*19.0+3.0))*0.42;
      float f=1.0-r/max(body,0.02)-(1.0-n)*(1.25+1.9*h)+0.50;
      if(f<=0.0) continue;
      float hot=clamp(f*(1.55-0.95*h),0.0,1.0);
      // Thin gas glows; it hides little of what is behind it.
      dens=smoothstep(0.02,0.20,f)*mix(2.6,13.0,hot);
      c=mix(vec3(0.62,0.07,0.008),vec3(1.0,0.26,0.022),smoothstep(0.0,0.26,hot));
      c=mix(c,vec3(1.0,0.56,0.09),smoothstep(0.20,0.52,hot)); c=mix(c,vec3(1.0,0.88,0.52),smoothstep(0.50,0.90,hot));
      // Blue where the gas first lights, close over the coals.
      c=mix(c,vec3(0.16,0.30,1.0),0.28*(1.0-smoothstep(0.02,0.08,h))*(1.0-hot));
    } else if(kind==1){
      float y=(q.y+0.94)/1.86;
      if(y<0.0 || y>1.0) continue;
      vec2 l=q.xz-y*(1.25-0.5*y)*vec2(0.15*sin(y*3.1-t*1.2),0.12*cos(y*2.6-t*1.0));
      float r=length(l),w=0.045+0.50*pow(y,1.9)+0.13*y,x=r/w,skirt=smoothstep(0.17,0.0,y)*smoothstep(0.52,0.10,r);
      if(x>1.25 && skirt<=0.0) continue;
      // One steady turn plus a fixed twist, so it never winds itself up.
      vec2 k=hallTurn(l/max(w,0.05),t*4.2-y*7.5);
      float n=hallNoise2(vec3(k*2.3,y*5.5-t*0.9)),band=0.5+0.5*sin(atan(k.y,k.x)*2.0+y*9.0+n*3.0);
      float wall=smoothstep(1.16,0.86,x+(n-0.5)*0.5)*(0.30+0.70*smoothstep(0.15,0.75,x));
      dens=wall*clamp(n*2.6-1.25+0.75*band,0.0,1.4)*(13.0-7.0*y)*smoothstep(0.96,0.58,y);
      float m=hallNoise2(vec3(hallTurn(q.xz,t*2.4)*5.0,y*9.0-t*0.5));
      dens+=skirt*clamp(m*2.2-0.75,0.0,1.0)*5.0;
      float sun=clamp(0.5+0.5*dot(l/max(r,0.02),vec2(-0.62,-0.45)*sign(F.z+1e-4)*vec2(1.0,-1.0)),0.0,1.0);
      c=mix(vec3(0.62,0.68,0.80),vec3(0.50,0.42,0.33),skirt*0.8)*(0.12+0.80*sun*sun+0.75*(n-0.4)+0.26*band);
      c+=vec3(0.45,0.50,1.0)*tint.b*exp(-3.0*r)*smoothstep(0.35,0.75,y)*1.6;
    } else {
      vec3 e=q/vec3(0.76,0.42,0.64); e.y=e.y<0.0 ? e.y*1.6 : e.y;
      vec3 at=q*3.1+vec3(t*0.10,0.0,t*0.05);
      float d=1.0-length(e),n=hallNoise2(at)*0.8+fxNoise(at*4.9)*0.2,f=d*1.25+(n-0.60)*1.25;
      if(f<=0.0) continue;
      dens=min(f*22.0,11.0);
      // How much cloud lies toward the light.
      float over=max((1.0-length(e+vec3(-0.22,0.42,0.10)))*1.25+(hallNoise2(at+vec3(-0.6,0.62,0.3))-0.60)*1.25,0.0),lit=exp(-over*3.4);
      c=mix(vec3(0.15,0.18,0.25),vec3(0.86,0.90,0.97),lit)*(0.55+0.45*smoothstep(-0.35,0.35,q.y));
      c+=vec3(0.70,0.78,1.0)*tint.b*exp(-5.0*dot(q-vec3(tint.r-0.5,-0.05,0.0),q-vec3(tint.r-0.5,-0.05,0.0)))*1.5;
    }
    float a=1.0-exp(-dens*ds*1.7);
    sum+=(1.0-al)*a*c; al+=(1.0-al)*a;
    if(al>0.985) break;
  }
  return vec4(sum/max(al,0.004),al) ;
}
// What the hall's solid pieces are made of. The vertex colour brings the
// light; this adds the grain, worked out from the place in the world.
// 0 stone, 1 charred wood, 2 cast iron, 3 coal, 4 poured melt, 5 snow.
vec4 hallGrain(vec4 tint,int what,float t){
  vec3 p=vWorldPos,to=normalize(vec3(-0.45,0.80,NY_CAM_POS.z>p.z ? 0.45 : -0.45)),c=tint.rgb;
  float near=1.0-smoothstep(3.0,9.0,length(NY_CAM_POS-p));
  if(what==0){
    float a=fxFbm(p*21.0),b=fxFbm(p*21.0+to*0.40),fleck=fxNoise(p*110.0);
    return vec4(c*(0.62+0.72*a)*clamp(1.0+4.2*(a-b),0.40,1.8)*(1.0+near*0.70*(fleck-0.5))+c.brg*0.05*a,1.0) ;
  }
  if(what==1){
    // Checked into blocks by the heat: dark plates, grey ash on the edges
    // that face up, and fire deep in the cracks where it is hottest.
    vec3 q=p*vec3(30.0,15.0,30.0); q+=0.9*(fxNoise(p*22.0)-0.5);
    float a=abs(fxNoise(q)-0.5),b=abs(fxNoise(q*2.1+5.0)-0.5),crack=max(1.0-a*9.0,(1.0-b*8.0)*0.7),fibre=fxNoise(p*vec3(120.0,18.0,120.0));
    float hot=clamp((c.r-c.b*2.0)*2.6,0.0,1.0),beat=0.55+0.45*sin(t*1.9+11.0*fxNoise(p*7.0));
    vec3 wood=c*(0.55+0.75*fibre)*(1.0-0.65*clamp(crack,0.0,1.0)); wood=mix(wood,vec3(0.34,0.32,0.31)*(0.4+c.r),0.35*smoothstep(0.60,0.80,fxFbm(p*24.0))*near);
    return vec4(wood+vec3(1.0,0.27,0.035)*clamp(crack,0.0,1.0)*hot*beat*1.15,1.0) ;
  }
  if(what==2){
    float a=fxFbm(p*24.0),b=fxFbm(p*24.0+to*0.34),rust=smoothstep(0.52,0.72,fxFbm(p*5.5+3.0));
    vec3 iron=c*clamp(1.0+4.0*(a-b),0.40,2.0)*(0.80+0.40*a)*(1.0+near*0.30*(fxNoise(p*130.0)-0.5));
    return vec4(mix(iron,iron*vec3(1.75,0.86,0.52),rust*0.20),1.0) ;
  }
  if(what==3){
    float a=fxFbm(p*30.0),b=abs(fxNoise(p*36.0+2.0)-0.5),crack=clamp(1.0-b*7.0,0.0,1.0),ash=smoothstep(0.48,0.66,a);
    vec3 e=c*(0.45+1.10*crack)*(0.75+0.5*fxNoise(vec3(p.xz*14.0,t*0.9)));
    return vec4(mix(e,vec3(0.30,0.27,0.26)*(0.5+0.6*c.r),ash*0.55*(1.0-crack)),1.0) ;
  }
  if(what==4){
    // Thin dark skins ride down the pour and stretch.
    vec3 q=vec3(p.x*26.0,p.y*5.5+t*7.0,p.z*26.0); float a=fxNoise(q)*0.6+fxNoise(q*2.3+4.0)*0.4,skin=smoothstep(0.55,0.68,a);
    return vec4(mix(c*(0.94+0.24*a),vec3(0.78,0.17,0.02),skin*0.50),1.0) ;
  }
  float a=fxFbm(p*9.0),b=fxFbm(p*9.0+to*0.25),g=fxHash(floor(p*210.0));
  return vec4(c*clamp(1.0+0.9*(a-b),0.75,1.15)+vec3(0.8)*step(0.994,g)*near*(0.5+0.5*sin(t*2.0+g*4000.0)),1.0) ;
}
// The Lab's plain meeting the sky: a curtain round the eye, far out, that
// fades the floor beyond it into the air and lifts a pale band above.
// tint: daylight, and how low the sun stands.
vec4 hallHorizon(vec4 tint){
  vec3 ray=normalize(vWorldPos-NY_CAM_POS),sun=dot(scene.sun.xyz,scene.sun.xyz)>0.01 ? normalize(scene.sun.xyz) : vec3(0.0,1.0,0.0);
  float day=tint.r,warm=tint.g,mu=max(dot(ray,sun),0.0),storm=smoothstep(0.55,1.0,scene.sunColor.w);
  // The sky's own colour at the horizon (sky.frag.glsl), then the floor's.
  vec3 light=mix(vec3(1.0,0.965,0.87),vec3(1.0,0.50,0.24),warm),air=mix(vec3(0.60,0.80,0.98),mix(vec3(0.80,0.56,0.52),light,0.35+0.65*mu),warm);
  air=mix(mix(air,vec3(0.62,0.66,0.70),storm*0.86)+light*0.20*pow(mu,7.0)*(1.0-0.9*storm),vec3(0.019,0.036,0.085),1.0-day);
  vec3 ground=mix(vec3(0.030,0.036,0.055),mix(vec3(1.06,1.10,1.13),vec3(1.02,0.66,0.46),warm)*mix(1.0,0.62,storm),day),c=mix(air,ground,0.78);
  float a;
  if(ray.y<0.0){ float far=max(NY_CAM_POS.y,0.3)/max(-ray.y,1e-5); a=smoothstep(700.0,3600.0,far); }
  else { a=exp(-ray.y*21.0)*0.96; }
  return vec4(displayEncode(c,gl_FragCoord.xy),a) ;
}
// Jagged at every scale, the way a spark finds its path.
float hallJag(float x,float seed){
  float s=0.0,a=0.5,f=3.0;
  for(int i=0;i<5;i++){ float k=x*f+seed*7.3,n=floor(k),u=k-n; s+=a*(mix(fxHash(vec3(n,seed,float(i))),fxHash(vec3(n+1.0,seed,float(i))),u)-0.5); a*=0.54; f*=2.1; }
  return s ;
}
vec4 hallArc(vec4 tint,vec2 p,float wild,float aspect,float t){
  // Along x from -1 to 1, across y; aspect is length over height.
  float beat=t*11.0,slot=floor(beat),age=beat-slot,glow=0.0,core=0.0;
  for(int k=0;k<3;k++){
    float seed=mod(slot,512.0)+float(k)*37.0+floor(tint.r*64.0),x=p.x*0.5+0.5,e=0.012,hold=1.0-p.x*p.x,span=wild*(k==0 ? 1.0 : 1.5)*pow(max(hold,0.0),0.6);
    float y=span*(hallJag(x,seed)+0.16*sin(x*7.0+t*9.0+seed)),y1=span*(hallJag(x+e,seed)+0.16*sin((x+e)*7.0+t*9.0+seed));
    float slope=clamp((y1-y)/(e*2.0*aspect),-3.0,3.0),d=abs(p.y-y)/sqrt(1.0+slope*slope),power=k==0 ? 1.0 : 0.30*step(0.35,fxHash(vec3(seed,2.0,9.0)));
    if(abs(p.x)>1.0) d=length(vec2((abs(p.x)-1.0)*aspect,p.y));
    glow+=power*0.055/(d+0.055)*exp(-d*3.2); core+=power*smoothstep(0.034,0.006,d*(k==0 ? 1.0 : 1.6));
    if(k>0) continue;
    // Side branches leave the main path and die out.
    for(int j=0;j<3;j++){
      float h=fxHash(vec3(seed,float(j),4.0)),g=fxHash(vec3(seed,float(j),6.0)),x0=0.18+0.64*h,way=g>0.5 ? 1.0 : -1.0,len=0.35+0.45*fract(g*9.0);
      float y0=wild*pow(1.0-hallSq(x0*2.0-1.0),0.6)*(hallJag(x0,seed)+0.16*sin(x0*7.0+t*9.0+seed)),u=(p.y-y0)*way/len;
      if(u<0.0 || u>1.0) continue;
      float bx=(x0*2.0-1.0)*aspect+u*len*(h-0.5)*1.8+0.42*u*hallJag(u*0.7,seed+11.0+float(j)),bd=abs(p.x*aspect-bx),fade=(1.0-u);
      glow+=0.5*fade*0.040/(bd+0.040)*exp(-bd*5.0); core+=fade*0.8*smoothstep(0.020*fade+0.006,0.003,bd);
    }
  }
  float flash=tint.a*(1.0-0.45*age)*(fxHash(vec3(slot,5.0,1.0))>0.12 ? 1.0 : 0.4),edge=smoothstep(1.0,0.70,abs(p.y))*smoothstep(1.0+0.22/aspect,1.0,abs(p.x));
  core=clamp(core,0.0,1.0); glow=clamp(glow,0.0,1.4);
  return vec4(mix(mix(vec3(0.36,0.30,1.0),vec3(0.66,0.74,1.0),glow*0.7),vec3(1.0),core),clamp(core+glow*0.85,0.0,1.0)*flash*edge) ;
}
vec4 hallMelt(vec4 tint,vec2 p,int variant,vec3 F,vec3 R,vec3 U,float t){
  if(variant==1){
    // The pour is a round, smooth rope that thins as it speeds up.
    float fall=0.5-p.y*0.5,w=(0.86-0.34*sqrt(clamp(fall,0.0,1.0)))+0.035*sin(p.y*7.0+t*5.0)+0.25*smoothstep(0.94,1.0,fall),x=p.x/w;
    if(abs(x)>=1.0) return vec4(0.0);
    float z=sqrt(1.0-x*x),run=sqrt(fall+0.02)*5.0-t*3.0,n=hallNoise2(vec3(asin(x)*1.5,run,1.0)),skin=smoothstep(0.60,0.74,fxNoise(vec3(asin(x)*2.6,run*1.7,7.0)))*(0.35+0.65*fall);
    float hot=clamp(z*0.95+(n-0.5)*0.55-0.10,0.0,1.0);
    vec3 c=mix(vec3(0.78,0.10,0.01),vec3(1.0,0.42,0.04),smoothstep(0.10,0.45,hot)); c=mix(c,vec3(1.0,0.93,0.60),smoothstep(0.45,0.92,hot));
    c=mix(c,vec3(0.60,0.09,0.015),skin*0.65);
    return vec4(c,smoothstep(1.0,0.90,abs(x))) ;
  }
  if(variant==2){
    // A bubble's dome: only the part above the melt.
    float r2=dot(p,p); if(r2>=1.0) return vec4(0.0);
    vec3 N=R*p.x+U*p.y+F*sqrt(1.0-r2); if(N.y<0.0) return vec4(0.0);
    float n=hallNoise2(N*3.2+tint.r*9.0),plate=smoothstep(0.50,0.60,n);
    vec3 c=mix(vec3(1.0,0.50,0.07),vec3(1.0,0.88,0.42),N.y*(1.0-n)*1.4); c=mix(c,vec3(0.10,0.03,0.02)+vec3(0.55,0.12,0.02)*N.y,plate*(1.0-tint.g));
    return vec4(c+hallSq(clamp(dot(N,normalize(vec3(-0.4,0.8,0.4))),0.0,1.0))*0.12,smoothstep(1.0,0.90,r2)) ;
  }
  float r=length(p); if(r>1.0) return vec4(0.0);
  if(variant==4){ float n=hallNoise2(vec3(p*2.2,t*0.5)); return vec4(mix(vec3(1.0,0.42,0.05),vec3(1.0,0.92,0.58),n),1.0) ; }
  // The pool: plates of dark crust drift out from where the pour lands, and
  // the melt shows in the cracks between. Plates stand a little proud of it.
  vec3 V=normalize(NY_CAM_POS-vWorldPos); vec2 land=vec2(0.32,variant==3 ? 0.42 : -0.42),slide=V.xz/max(V.y,0.25)*0.030;
  float edge=1.0,side=1.0; vec2 mine=vec2(0.0);
  for(int pass=0;pass<2;pass++){
    vec2 q=p-(pass==0 ? vec2(0.0) : slide); q+=0.17*vec2(fxNoise(vec3(q*3.2,t*0.10)),fxNoise(vec3(q*3.2,t*0.10+9.0)))+0.060*vec2(fxNoise(vec3(q*13.0,3.0)),fxNoise(vec3(q*13.0,8.0)))+0.022*vec2(fxNoise(vec3(q*34.0,3.0)),fxNoise(vec3(q*34.0,8.0)));
    q=hallTurn(q,0.06*t)*2.7; vec2 cell=floor(q),near=vec2(0.0); float d1=9.0;
    for(int j=-1;j<=1;j++) for(int i=-1;i<=1;i++){ vec2 g=cell+vec2(i,j),o=g+0.5+0.36*sin(t*0.22+6.283*vec2(fxHash(vec3(g,1.0)),fxHash(vec3(g,2.0))))-q; float d=dot(o,o); if(d<d1){ d1=d; near=o; mine=g; } }
    float e=9.0;
    for(int j=-2;j<=2;j++) for(int i=-2;i<=2;i++){ vec2 g=cell+vec2(i,j),o=g+0.5+0.36*sin(t*0.22+6.283*vec2(fxHash(vec3(g,1.0)),fxHash(vec3(g,2.0))))-q,k=o-near; if(dot(k,k)>1e-4) e=min(e,dot(0.5*(near+o),normalize(k))); }
    if(pass==0) edge=e; else side=e;
  }
  float wet=exp(-hallSq(length(p-land)*3.0)),rough=hallNoise2(vec3(p*9.0,3.0)),crack=0.030+0.13*wet+0.13*max(fxNoise(vec3(p*2.4,t*0.08))-0.42,0.0)+0.04*(rough-0.5)+0.05*smoothstep(0.86,1.0,r);
  float crust=smoothstep(crack,crack+0.05,edge)*(1.0-smoothstep(0.35,0.75,wet)),wall=smoothstep(crack,crack+0.05,side)*(1.0-crust);
  float n=hallNoise2(vec3(p*3.6,t*0.35)),hot=clamp(0.42+0.75*(n-0.4)+0.6*wet+(crack-edge)*2.2,0.0,1.0);
  vec3 melt=mix(vec3(0.92,0.20,0.015),vec3(1.0,0.50,0.05),smoothstep(0.15,0.50,hot)); melt=mix(melt,vec3(1.0,0.92,0.52),smoothstep(0.55,1.0,hot));
  // Cooled skin: rough, thin at its rim where the heat shows through, and
  // veined with hairline cracks. The wet black glass takes a little light.
  float grit=fxFbm(vec3(p*21.0,4.0)),vein=smoothstep(0.075,0.0,abs(fxNoise(vec3(p*7.5,12.0))-0.5))*smoothstep(0.42,0.75,fxNoise(vec3(p*3.1,t*0.12+20.0)));
  vec3 rock=vec3(0.062,0.040,0.036)*(0.35+1.7*grit*grit*1.6)+vec3(0.95,0.20,0.02)*(exp(-(edge-crack)*17.0)*0.85+vein*0.55*(0.4+0.6*grit))+vec3(0.09,0.018,0.004)*fxHash(vec3(mine,4.0))+vec3(0.10,0.11,0.13)*hallSq(max(grit-0.52,0.0)*3.0);
  return vec4(mix(mix(melt,melt*0.55,wall*0.6),rock,crust),smoothstep(1.0,0.98,r)) ;
}
vec4 hallPixel(float kind,vec4 tint){
  int k=int(kind)-16,variant=int(floor((vUV.y+4.0)/8.0));
  vec2 p=vec2(vUV.x-8.0*kind,vUV.y-8.0*float(variant));
  float t=vUV2.x,D=vUV2.y;
  vec3 F=normalize(vNormal),R=normalize(cross(vec3(0,1,0),F)+vec3(1e-5,0,0)),U=cross(F,R);
  if(k==0 && variant==1){
    // A snowflake: six round-ended arms with twigs, tumbling as it falls. No
    // two alike: tint.r picks where the twigs sit, tint.b how it lies. Lines
    // stay wider than a pixel and fade over two, and twigs that could not be
    // told apart are left out, so nothing steps or crawls as it moves.
    float seed=tint.r*7.0+tint.b*5.0,tip=0.80+0.20*cos(t*(0.5+0.6*tint.g)+seed*3.0); vec2 e=hallTurn(p,seed); e.y/=tip;
    vec2 q=hallTurn(e,tint.b*6.283+t*(tint.g-0.5)*0.5); float px=max(length(fwidth(p))*0.7071,1e-3),r=length(q),a=atan(q.y,q.x);
    float rim=max(1.0-dot(p,p),0.0);
    if(px>0.16) return vec4(vec3(0.93,0.97,1.0),tint.a*rim*rim*rim) ;
    a=abs(mod(a+0.5235988,1.0471976)-0.5235988); vec2 u=vec2(cos(a),sin(a))*r;
    float w=max(0.060,0.62*px),d=length(vec2(u.x-clamp(u.x,0.0,0.84),u.y))-w*(1.15-0.35*u.x);
    int twigs=px<0.026 ? 3 : (px<0.060 ? 2 : 1);
    for(int i=0;i<twigs;i++){
      float at=(twigs==1 ? 0.48 : 0.32)+(twigs==3 ? 0.19 : 0.27)*float(i)+0.06*tint.r,len=(0.34-0.09*float(i))*(0.75+0.4*fract(seed*1.7+0.31*float(i)));
      vec2 v=u-vec2(at,0.0),g=vec2(0.5,0.8660254); d=min(d,length(v-g*clamp(dot(v,g),0.0,len))-w*0.80);
    }
    // A six-sided plate in the middle, open inside when there is room.
    float hex=u.x*0.8660254+u.y*0.5; d=min(d,px<0.030 ? abs(hex-0.17)-w*0.7 : hex-0.13);
    float flake=max(smoothstep(px,-px,d),0.13*rim*rim);
    return vec4(mix(vec3(0.72,0.86,1.0),vec3(1.0),smoothstep(0.55,0.90,tip)),tint.a*flake) ;
  }
  if(k==0){
    // A leaf: two arcs, a midrib, lit from both sides.
    float w=0.55*(1.0-p.y*p.y)*(0.80+0.25*p.y),px=max(fwidth(p.x),1e-3);
    float body=smoothstep(px,-px,abs(p.x)-w)*step(abs(p.y),1.0);
    float rib=smoothstep(0.06,0.02,abs(p.x))+0.5*smoothstep(0.10,0.03,abs(fract(p.y*3.0-abs(p.x)*1.6)-0.5));
    vec3 V=normalize(NY_CAM_POS-vWorldPos),L=normalize(vec3(-0.4,0.8,0.45));
    float side=dot(F,V)*dot(F,L),lit=side>0.0 ? abs(dot(F,L)) : 0.55*abs(dot(F,L));
    return vec4(tint.rgb*(0.34+0.85*lit)*(1.0-0.22*rib),tint.a*body) ;
  }
  if(k==1){
    // A bubble: almost nothing in the middle, colours at the rim.
    float r2=dot(p,p); if(r2>=1.0) return vec4(0.0);
    vec3 n=vec3(p,sqrt(1.0-r2)); float f=hallSq(1.0-n.z);
    float path=(360.0+240.0*(p.y*0.5+0.5)+70.0*sin(t*1.7+p.x*4.0+tint.a*20.0))*2.0*sqrt(1.0-r2/1.77);
    vec3 film=0.5-0.5*cos(6.2831853*path/vec3(650.0,535.0,440.0));
    float win=smoothstep(0.10,0.06,max(abs(p.x+0.42-0.10*p.y),abs(p.y-0.46)*0.8))+0.55*smoothstep(0.09,0.05,length(p-vec2(0.40,-0.48)));
    float a=clamp(0.05+0.95*f,0.0,1.0)*smoothstep(1.0,0.96,r2);
    return vec4(mix(film*tint.rgb+0.10,vec3(1.0),win),max(a,win*0.8)) ;
  }
  if(k==2){
    // Water in the air: a drop or a streak, head at the top of the card.
    float w=mix(0.55,1.0,smoothstep(-1.0,0.55,p.y))*sqrt(max(1.0-p.y*p.y,0.0)),x=p.x/max(w,0.01);
    float fine=fwidth(p.x); if(fine>0.30){ float s=max(1.0-dot(p,p),0.0); return vec4(mix(tint.rgb,vec3(0.94,0.98,1.0),0.75),tint.a*s*(2.0-s)*0.9) ; }
    if(abs(x)>=1.0) return vec4(0.0);
    float z=sqrt(1.0-x*x),shine=smoothstep(0.34,0.08,length(vec2(x+0.34,(p.y-0.42)*1.5)));
    vec3 c=mix(vec3(0.86,0.95,1.0),tint.rgb*0.75,z*0.65)+vec3(1.0)*shine;
    return vec4(c,tint.a*(0.30+0.62*(1.0-z*z)+shine)*smoothstep(-1.0,0.2,p.y)*smoothstep(1.0,0.86,abs(x))) ;
  }
  if(k==3) return hallBall(tint,p,variant,F,R,U,t,D);
  if(k==4) return hallTrace(tint,p,variant,F,R,U,t,D);
  if(k==5) return hallHole(tint,p,F,R,U,t,D);
  if(k==6) return hallShield(tint,p,(variant&1)==1 ? -1.0 : 1.0,F,R,U,t,D);
  if(k==7){
    // Running water as clear, rounded ribbons. Falling off a bowl (variant 0,
    // 1) there is one to each of the twelve scallops: joined at the lip,
    // drawing in as they speed up. A jet (2) is one ribbon on its own card,
    // whole as it leaves and beading as it comes down; 3 stands upright.
    float q=0.5-0.5*p.y,x,w,px,n,m,run; vec3 V=normalize(NY_CAM_POS-vWorldPos),T,O;
    if(variant>1){
      T=F; O=normalize(cross(T,R)); O=normalize(V-T*dot(V,T)); run=q*D*11.0-t*10.0;
      n=fxNoise(vec3(run*0.9,tint.a*37.0,2.0)); m=fxNoise(vec3(run*2.3,tint.a*61.0,7.0));
      float late=variant==3 ? smoothstep(0.55,1.0,q) : smoothstep(0.40,1.0,q);
      w=(0.52+0.30*q)*(1.0-late*0.75*smoothstep(0.35,0.75,m))*(0.85+0.3*n);
      // The tall one swells toward its crown and closes in a dome.
      if(variant==3) w=(0.40+0.42*q*q)*(0.90+0.20*n)*min((1.0-q)*3.4,1.0);
      px=fwidth(p.x); x=p.x;
    }else{
      vec2 dir=normalize(F.xz); float ang=atan(dir.y,dir.x)*1.9098593; run=q*D*9.0-t*8.0;
      x=2.0*(fract(ang+0.5)-0.5); float id=mod(floor(ang+0.5),12.0); px=length(fwidth(dir))*3.8197186;
      n=fxNoise(vec3(run*0.55,id*7.3,1.0)); m=fxNoise(vec3(run*1.15,id*5.1,x*1.2+4.0));
      T=vec3(-dir.y,0.0,dir.x); O=vec3(dir.x,0.45*(1.0-q),dir.y); if(dot(O,V)<0.0) O=-O;
      // Below the join a ribbon swings and swells a little with each wave.
      float open=smoothstep(0.02,0.40,q); x+=open*0.22*(n-0.5); w=mix(mix(1.12,0.50,pow(open,0.7)),0.27,smoothstep(0.30,1.0,q))*(1.0+open*0.70*(m-0.5));
    }
    float a=x/max(w,0.02),e=px/max(w,0.02),cover=smoothstep(1.0+0.6*e,1.0-1.2*e,abs(a));
    // Seen edge-on the sheet thins out instead of ending in a hard step.
    if(variant<2) cover*=smoothstep(0.02,0.30,abs(dot(normalize(O),V)));
    if(cover<=0.0) return vec4(0.0);
    a=clamp(a,-1.0,1.0); float z=sqrt(1.0-a*a),far=smoothstep(0.55,1.0,q);
    vec3 N=normalize(O*(0.30+z)+T*(a*1.05+0.35*(n-0.5))+vec3(0.0,0.5*(m-0.5),0.0));
    float f=0.04+0.96*pow(1.0-clamp(dot(N,V),0.0,1.0),3.0);
    // Two gleams run down each ribbon, broken up by the waves.
    float g1=smoothstep(0.17+e,0.09-e*0.5,abs(a+0.40+0.22*(n-0.5)))*smoothstep(0.40,0.54,m),g2=smoothstep(0.10+e,0.04,abs(a-0.52))*smoothstep(0.45,0.62,n)*0.6;
    float froth=variant>1 ? 0.35*smoothstep(0.5,1.0,q) : smoothstep(0.80-0.42*far,0.92-0.42*far,fxNoise(vec3(run*2.6,x*7.0,n*2.0+3.0))*0.75+m*0.25+0.10*far);
    vec3 c=mix(vec3(0.10,0.34,0.46),vec3(0.50,0.80,0.92),clamp(f*1.1+0.12*(1.0-z),0.0,1.0))+hallRoom(reflect(-V,N),0.14,(variant&1)==1 ? -1.0 : 1.0)*(0.18+0.55*f);
    c=mix(c,vec3(0.95,0.99,1.0),clamp(max(g1,g2)+froth*0.85,0.0,1.0));
    float body=clamp(0.24+0.50*f+0.80*max(g1,g2)+0.62*froth+(variant>1 ? 0.22 : 0.0),0.0,0.96);
    return vec4(c,cover*body) ;
  }
  if(k==8) return hallMelt(tint,p,variant,F,R,U,t);
  if(k==9) return hallVolume(tint,p,variant,F,R,U,t,D);
  if(k==13) return hallHorizon(tint);
  if(k==14) return hallGrain(tint,variant,t);
  if(k==15){
    // A ripple from one landing drop. Its age is in tint.r.
    float r=length(p); if(r>1.0) return vec4(0.0);
    float at=0.12+0.80*tint.r,x=(r-at)*13.0,w=exp(-x*x)+0.45*exp(-hallSq(x+3.4)),s=0.55+0.45*dot(p/max(r,0.01),vec2(-0.6,-0.8));
    return vec4(vec3(0.72,0.88,1.0)*(0.7+0.6*s),w*(1.0-tint.r)*(1.0-tint.r)*(0.35+0.65*s)) ;
  }
  if(k==10){
    // A stone basin of clear water. Rings run out from where the fall lands
    // (tint.a, a share of the radius); foam gathers there and thins away.
    float r=length(p); if(r>1.0) return vec4(0.0);
    vec3 V=normalize(NY_CAM_POS-vWorldPos); vec2 dir=p/max(r,0.02),g=vec2(0.0); float land=tint.a,face=(variant&1)==1 ? -1.0 : 1.0,size=D;
    float d=r-land,near=(variant&2)!=0 ? 0.0 : exp(-abs(d)*7.0);
    for(int i=0;i<4;i++){ float a=float(i)*2.4+0.7,k2=(13.0+9.0*float(i))*size; vec2 w=vec2(cos(a),sin(a)); g+=w*cos(dot(p,w)*k2-t*(2.2+0.8*float(i))+3.0*fxNoise(vec3(p*3.0,float(i))))*0.055; }
    g+=dir*sign(d)*cos(abs(d)*62.0*size-t*11.0+2.5*fxNoise(vec3(p*5.0,t*0.6)))*(0.05+0.24*near);
    vec2 u=p*size; g+=(vec2(fxNoise(vec3(u*17.0,t*1.6)),fxNoise(vec3(u*17.0,t*1.6+9.0)))-0.5)*0.55*near;
    // Impacts under the rain and storm clouds. Perturb the actual
    // reflection normal and refracted floor together, fading subpixel rings.
    if((variant&2)!=0){
      vec2 cell=floor(u*5.0),local=fract(u*5.0)-.5;
      float seed=fxNoise(vec3(cell,3.8)),age=fract(t*1.65+seed*9.);
      vec2 off=local-.16*vec2(sin(seed*74.),cos(seed*91.));
      float dist=length(off),wave=dist-.34*age;
      float band=exp(-280.*wave*wave)*(1.-age)*(1.-smoothstep(.31,.49,dist));
      g+=off/max(dist,.001)*sin(wave*40.)*band*.23*(1.-smoothstep(.014,.04,fwidth(r)));
    }
    vec3 n=normalize(vec3(g.x,1.0,g.y)); float f=0.03+0.97*pow(1.0-clamp(dot(n,V),0.0,1.0),5.0);
    // The floor seen through it, and the bright net the waves throw there.
    vec2 q=u-V.xz/max(V.y,0.3)*0.16+g*0.22,c1=q*7.0; float net=0.0;
    for(int i=0;i<3;i++){ c1+=vec2(sin(c1.y*1.3+t*1.0+float(i)),cos(c1.x*1.4-t*0.8+float(i)*2.0))*0.8; net+=1.0-abs(sin(c1.x+c1.y)); }
    net=net/3.0; net=net*net*net*net*2.0;
    vec3 c=tint.rgb*(1.10+0.55*fxFbm(vec3(q*6.0,2.0)))*(1.15-0.45*r)+tint.rgb*vec3(1.5,2.0,2.0)*net*0.85;
    c=mix(c,hallRoom(reflect(-V,n),0.10,face),clamp(f*1.1+0.07,0.0,1.0));
    // Foam lies round each of the twelve landings, opening into lace as it
    // drifts off.
    float foam=0.0,edge=max(fwidth(u.x),fwidth(u.y))*22.0;
    if((variant&2)==0){
      float turn=2.0*(fract(atan(dir.y,dir.x)*1.9098593+0.5)-0.5)*0.2617994*land*size,off=length(vec2(turn,d*size)),spread=0.034+0.075*size;
      vec2 b1=u*34.0+vec2(fxNoise(vec3(u*9.0,t*0.5)),fxNoise(vec3(u*9.0,t*0.5+8.0)))*2.6-dir*sign(d)*t*0.9;
      float lace=abs(fxNoise(vec3(b1,t*0.55))-0.5)*2.0,lump=fxNoise(vec3(u*16.0,t*1.3)),old=clamp(off/spread,0.0,2.0);
      foam=(1.-smoothstep(0.42-edge*0.5,0.62+edge,old+0.55*(lump-0.5)))*0.95;
      foam=max(foam,(1.-smoothstep(0.06,0.24+edge*0.6,lace+0.10*old))*(1.-smoothstep(0.55,1.90,old))*0.80);
    }
    c=mix(c,vec3(0.90,0.97,1.0)*(0.90+0.10*n.x),foam)+vec3(0.05,0.10,0.12)*smoothstep(0.93,0.99,r);
    return vec4(c,1.-smoothstep(0.985,1.0,r)) ;
  }
  if(k==12) return hallPane(variant/2,tint,p,variant,normalize(NY_CAM_POS-vWorldPos),(variant&1)==1 ? -1.0 : 1.0,t);
  // A beam: white core, coloured skin, pulses running along it.
  float core=exp(-11.0*p.x*p.x),halo=exp(-3.6*p.x*p.x)*0.50-0.0137,run=0.86+0.14*sin(D*9.0-t*14.0);
  return vec4(mix(tint.rgb,vec3(1.0),core*0.86),tint.a*clamp((core+max(halo,0.0))*run,0.0,1.0)) ;
}
vec4 effectColor(vec4 tint){
  float kind=floor((vUV.x+4.0)/8.0);
  if(kind<0.5){ return tint ; }
  if(kind>15.5) return hallPixel(kind,tint);
  if(kind==10.0) return portalPixel(int(vUV.y+0.5));
  if(kind==8.0 || kind==9.0){
    return portalVeil(kind<8.5);
  }
  vec3 V=normalize(NY_CAM_POS-vWorldPos);
  vec3 L=dot(scene.sun.xyz,scene.sun.xyz)>0.5 ? normalize(scene.sun.xyz) : normalize(vec3(0.4,0.8,0.45));
  if(kind<1.5){
    // A puff: noise eats the density from the rim as it thins, and a round
    // normal roughened by the same noise takes the sun.
    float seed=floor((vUV.y+2.0)/4.0);
    vec2 p=vec2(vUV.x-8.0,vUV.y-4.0*seed);
    float r=length(p);
    if(r>=1.0){ return vec4(0.0) ; }
    vec3 q=vec3(p*1.55,seed*3.17+(1.0-tint.a)*1.1);
    float n=fxFbm(q);
    float gx=fxFbm(q+vec3(0.16,0,0))-n, gy=fxFbm(q+vec3(0,0.16,0))-n;
    float body=clamp((1.0-r)*1.75+(n-0.56)*2.4,0.0,1.0);
    body*=smoothstep(1.0,0.72,r);
    vec3 R=normalize(cross(vec3(0,1,0),V)+vec3(1e-5,0,0)),U=cross(V,R);
    vec3 N=normalize(R*(p.x-gx*4.0)+U*(p.y-gy*4.0)+V*sqrt(max(1.0-r*r,0.05)));
    float sun=clamp(dot(N,L)*0.62+0.38,0.0,1.0);
    float through=pow(clamp(dot(-V,L),0.0,1.0),5.0)*(1.0-body)*0.7;
    vec3 light=mix(vec3(0.50,0.57,0.68),vec3(0.62),0.5+0.5*N.y)*0.66+vec3(1.0,0.95,0.86)*(sun*0.62+through);
    return vec4(tint.rgb*light,tint.a*body) ;
  }
  if(kind<2.5){
    // Solid bits with a real normal. vUV.y is the roughness.
    vec3 N=normalize(vNormal); if(dot(N,V)<0.0){ N=-N ; }
    vec3 H=normalize(L+V),Rv=reflect(-V,N);
    float metal=1.0-vUV.y;
    float diff=clamp(dot(N,L),0.0,1.0),spec=pow(clamp(dot(N,H),0.0,1.0),mix(12.0,120.0,metal));
    vec3 env=mix(vec3(0.20,0.19,0.18),vec3(0.74,0.84,0.98),smoothstep(-0.15,0.35,Rv.y));
    vec3 matte=tint.rgb*(vec3(0.36,0.40,0.46)+vec3(0.78,0.74,0.66)*diff);
    vec3 shiny=tint.rgb*(env*1.05+vec3(0.25)*diff)+mix(vec3(1.0),tint.rgb,0.5)*spec*1.6;
    return vec4(mix(matte,shiny,metal),tint.a) ;
  }
  if(kind<3.5){
    float r2=dot(vec2(vUV.x-24.0,vUV.y),vec2(vUV.x-24.0,vUV.y));
    float glow=max(exp(-3.6*r2)-0.0273,0.0);
    return vec4(mix(tint.rgb,vec3(1.0),glow*glow*0.55),tint.a*glow) ;
  }
  if(kind==13.0){
    // Rubber on the road: ribs of the tread, streaks pulled along the slide,
    // grain of the asphalt showing through, and a torn soft edge.
    float x=vUV.x-104.0,s=vUV.y;
    float wide=max(fwidth(x),1e-4),far=smoothstep(.05,.45,wide);
    float torn=fxNoise(vec3(s*2.1,x>0.0 ? 3.0 : 9.0,1.0))*.16+fxNoise(vec3(s*9.0,x>0.0 ? 5.0 : 2.0,4.0))*.08;
    float edge=1.0-smoothstep(.70,1.0,abs(x)+torn);
    float rib=mix(.62+.38*smoothstep(.10,.30,abs(fract(x*2.0+.5)-.5)),.86,far);
    float streak=fxNoise(vec3(x*8.0,s*.55,2.0))*.6+fxNoise(vec3(x*19.0,s*1.3,6.0))*.4;
    float grain=mix(fxNoise(vec3(x*21.0,s*70.0,8.0)),.5,smoothstep(.15,.6,fwidth(s)*70.0));
    float shoulder=mix(.80,1.12,smoothstep(.25,.72,abs(x)));
    // A faint mark is only streaks; a heavy one fills in.
    float laid=mix(smoothstep(.30,.75,streak),1.0,tint.a)*mix(1.0,.55+.75*grain,1.0-.6*tint.a);
    return vec4(tint.rgb,clamp(tint.a*edge*rib*shoulder*laid,0.0,.94)) ;
  }
  if(kind==14.0){
    // Still water seen from above or below: slow swell and fine ripples bend
    // the sky in it, the sun breaks up into glints, light gathers in lines.
    // Metres across the quad; the scene itself is stored at another scale.
    vec2 q=vec2((vUV.x-112.0)*2.0,vUV.y),g=vec2(0.0);
    float t=vUV2.x,cell=max(length(dFdx(q)),length(dFdy(q)));
    for(int i=0;i<5;i++){
      float a=float(i)*2.399+.4,f=2.1*pow(1.72,float(i)),h=.052/pow(1.25,float(i));
      vec2 d=vec2(cos(a),sin(a));
      // A ripple finer than a pixel is left out, not sampled at random.
      h*=1.0-smoothstep(.5,1.6,cell*f);
      g+=d*h*cos(dot(q,d)*f+t*sqrt(f)*1.15+2.0*fxNoise(vec3(q*.55,t*.13+float(i))));
    }
    vec3 N=normalize(vec3(-g.x,1.0,-g.y)); if(V.y<0.0) N=-N;
    float f0=pow(1.0-clamp(dot(N,V),0.0,1.0),5.0),mirror=.03+.97*f0;
    vec3 R=reflect(-V,N),H=normalize(L+V);
    vec3 sky=mix(vec3(.70,.80,.90),vec3(.22,.45,.78),smoothstep(.0,.65,R.y));
    float glint=pow(clamp(dot(N,H),0.0,1.0),420.0)*2.2+pow(clamp(dot(N,H),0.0,1.0),60.0)*.16;
    float web=1.0-abs(fxNoise(vec3(q*2.3+g*7.0,t*.32))-.5)*2.0; web=pow(web,6.0)*(1.0-smoothstep(.05,.22,cell));
    vec3 c=mix(tint.rgb*(.80+.35*(g.x+g.y)*8.0),sky,clamp(mirror*1.15,0.0,1.0))+vec3(1.0,.96,.86)*glint+vec3(.70,.95,1.0)*web*.42;
    return vec4(c,clamp(tint.a+.75*mirror+glint+.26*web+.35*abs(g.x+g.y),0.0,1.0)) ;
  }
  if(kind==12.0){
    // Vapour behind a flying body: dense in the middle, torn into wisps as it
    // ages, lit by the sun from behind.
    float across=vUV.x-96.0,soft=1.0-across*across;
    float wisp=fxFbm(vec3(vUV.y*1.7,across*0.9,vUV.y*0.31));
    float body=soft*soft*mix(1.0,smoothstep(0.30,0.72,wisp),0.55);
    float through=pow(clamp(dot(-V,L),0.0,1.0),4.0);
    return vec4(tint.rgb*(0.80+0.35*clamp(L.y,0.0,1.0)+0.55*through),tint.a*body) ;
  }
  // Spark: a thin white-hot core inside a coloured halo, brightest in front.
  float across=vUV.x-32.0,along=clamp(vUV.y,0.0,1.0);
  float core=exp(-22.0*across*across),halo=exp(-4.5*across*across)*0.42;
  float k=(core+halo)*along*along*smoothstep(1.0,0.93,along);
  return vec4(mix(tint.rgb,vec3(1.0,0.97,0.88),core*along*0.85),tint.a*k) ;
}
#endif
vec2 baseUv(){ return applyUvXf(((pc.baseUvXf1 & 0xc0000000u) == 0x40000000u) ? vUV2 : vUV, pc.baseUvXf0, pc.baseUvXf1) ; }
vec2 baseAtlasUv(vec2 uv,vec4 rect,uint index){
  // Clamp in the source tile's texel space, including linear edge samples.
  return (rect.xy + clamp(uv*rect.zw,vec2(0.5),rect.zw-0.5)) /
         vec2(textureSize(texSamplers[nonuniformEXT(index)],0));
}
vec2 mapUv(uint packedIndex, uint xf0, uint xf1){ return applyUvXf(((packedIndex & 0x10000u) != 0u) ? vUV2 : vUV, xf0, xf1) ; }

// ---------------------------------------------------------------- geometry
// The same view-projection matrix positions both scalar and indirect draws.
// Solve for the eye vector from clip X, Y and W. This also handles off-axis
// projections and keeps orthographic rays parallel across the entire frame.
vec3 surfaceToEye(vec3 position){
  mat4 rows = transpose(pc.vp);
  vec3 forward = rows[3].xyz;
  vec3 right = cross(rows[1].xyz,forward);
  vec3 up = cross(forward,rows[0].xyz);
  float det = dot(rows[0].xyz,right);
  if(abs(det)>1e-12){
    vec4 clip = pc.vp*vec4(position,1.0);
    vec3 ray = clip.x*right + clip.y*up + clip.w*cross(rows[0].xyz,rows[1].xyz);
    return -sign(det)*ray;
  }
  vec3 axis = cross(rows[0].xyz,rows[1].xyz);
  return dot(axis,axis)>1e-20 ? axis : vec3(0,0,1);
}

vec3 getNormal(){
  float nl = length(vNormal) ;
  if(nl >= 1e-5){ return vNormal / nl ; }
  vec3 g = cross(dFdy(vWorldPos), dFdx(vWorldPos)) ;
  float gl = length(g) ;
  return gl < 1e-12 ? vec3(0.0, 0.0, 1.0) : g / gl ;
}
float decodeNormalScale7(uint packedIndex){ return float((packedIndex >> 24u) & 127u) / 127.0 * 2.0 ; }
// Tangent frame of the front face; backFace mirrors the whole frame (and so the
// perturbed normal), as a double-sided sheet seen from behind.
vec3 applyNormalMap(vec3 N, bool backFace, uint packedIndex, uint xf0, uint xf1, float normalScale){
  uint normalIndex = packedIndex & 0xFFFFu ;
  if(normalIndex >= 1024u){ return N ; }
  vec2 uv = mapUv(packedIndex, xf0, xf1) ;
  vec3 N0 = backFace ? -N : N ;
  vec3 T ;
  vec3 B ;
  if(dot(vTangent.xyz, vTangent.xyz) > 1e-10){
    T = normalize(vTangent.xyz - N0 * dot(N0, vTangent.xyz)) ;
    B = cross(N0, T) * (vTangent.w < 0.0 ? -1.0 : 1.0) ;
  } else {
    // Screen-space tangent frame from position/UV derivatives; both axes are
    // solved, so mirrored UV islands keep the correct bitangent sign.
    vec3 dp1 = dFdx(vWorldPos) ;
    vec3 dp2 = dFdy(vWorldPos) ;
    vec2 duv1 = dFdx(uv) ;
    vec2 duv2 = dFdy(uv) ;
    float det = duv1.x * duv2.y - duv1.y * duv2.x ;
    if(abs(det) < 1e-20){ return N ; }
    vec3 t = (dp1 * duv2.y - dp2 * duv1.y) * sign(det) ;
    vec3 b = (dp2 * duv1.x - dp1 * duv2.x) * sign(det) ;
    t -= N0 * dot(N0, t) ;
    if(dot(t, t) < 1e-20){ return N ; }
    T = normalize(t) ;
    B = cross(N0, T) ;
    if(dot(B, b) < 0.0){ B = -B ; }
  }
  vec3 mapN = texture(texSamplers[nonuniformEXT(normalIndex)], uv).xyz * 2.0 - 1.0 ;
  if((packedIndex & 0x100000u) != 0u){
    // BC5_UNORM stores XY only. Reconstruct the positive hemisphere before
    // applying glTF normalScale (which intentionally changes the slope).
    mapN.z = sqrt(max(0.0, 1.0 - dot(mapN.xy, mapN.xy))) ;
  }
  mapN.xy *= normalScale ;
  vec3 n = normalize(mat3(T, B, N0) * mapN) ;
  return backFace ? -n : n ;
}

// ---------------------------------------------------------------- BRDF
float sat1(float x){ return clamp(x, 0.0, 1.0) ; }
float pow5(float x){ x = sat1(x) ; float x2 = x * x ; return x2 * x2 * x ; }
float max3(vec3 v){ return max(v.r, max(v.g, v.b)) ; }
vec3 F_Schlick(vec3 f0, vec3 f90, float VoH){ return f0 + (f90 - f0) * pow5(1.0 - VoH) ; }
float F_Schlick1(float f0, float f90, float VoH){ return f0 + (f90 - f0) * pow5(1.0 - VoH) ; }
float alphaOf(float roughness){ return max(roughness * roughness, MIN_ALPHA) ; }
float D_GGX(float NoH, float alpha){
  float a2 = alpha * alpha ;
  float d = NoH * NoH * (a2 - 1.0) + 1.0 ;
  return a2 / (PI * d * d) ;
}
// Height-correlated Smith visibility, V = G / (4 NoL NoV).
float V_Smith(float NoV, float NoL, float alpha){
  float a2 = alpha * alpha ;
  float gv = NoL * sqrt(NoV * NoV * (1.0 - a2) + a2) ;
  float gl = NoV * sqrt(NoL * NoL * (1.0 - a2) + a2) ;
  float s = gv + gl ;
#ifdef NY_VK_BRANCHLESS_OFF
  return s > 0.0 ? 0.5 / s : 0.0 ;
#else
  // Select a nonzero denominator even in inactive lanes, then mask them.
  bool valid = s > 0.0;
  return mix(0.0, 0.5 / mix(1.0, s, valid), valid);
#endif
}
float D_GGX_Aniso(float NoH, float ToH, float BoH, float at, float ab){
  float a2 = at * ab ;
  vec3 f = vec3(ab * ToH, at * BoH, a2 * NoH) ;
  float w2 = a2 / dot(f, f) ;
  return a2 * w2 * w2 / PI ;
}
float V_GGX_Aniso(float NoL, float NoV, float ToV, float BoV, float ToL, float BoL, float at, float ab){
  float gv = NoL * length(vec3(at * ToV, ab * BoV, NoV)) ;
  float gl = NoV * length(vec3(at * ToL, ab * BoL, NoL)) ;
  return 0.5 / (gv + gl) ;
}
float D_Charlie(float NoH, float sheenRoughness){
  float a = max(sheenRoughness * sheenRoughness, 0.0001) ;
  float invA = 1.0 / a ;
  float sin2h = max(1.0 - NoH * NoH, 0.0078125) ;
  return (2.0 + invA) * pow(sin2h, invA * 0.5) / (2.0 * PI) ;
}
// Neubelt & Pettineo cloth visibility.
float V_Neubelt(float NoV, float NoL){ return 1.0 / (4.0 * (NoL + NoV - NoL * NoV)) ; }
// Directional albedo of the Charlie sheen lobe (fit of the Khronos sheen
// E LUT); used to remove the sheen-reflected energy from the base layer.
float sheenAlbedo(float NoV, float sheenRoughness){
  float r = sat1(sheenRoughness) ;
  float c = 1.0 - NoV ;
  return clamp((0.09 + 0.33 * r) * (0.55 + 0.45 * c * c * c) + 0.06 * c * (1.0 - r), 0.0, 1.0) ;
}
// Split-sum environment BRDF (Karis analytic fit): x scales F0, y adds F90.
vec2 envBrdf(float roughness, float NoV){
  const vec4 c0 = vec4(-1.0, -0.0275, -0.572, 0.022) ;
  const vec4 c1 = vec4(1.0, 0.0425, 1.04, -0.04) ;
  vec4 r = roughness * c0 + c1 ;
  float a004 = min(r.x * r.x, exp2(-9.28 * NoV)) * r.x + r.y ;
  return max(vec2(-1.04, 1.04) * a004 + r.zw, vec2(0.0)) ;
}

#ifndef NY_LIT_FAST
// Thin-film interference (Belcour & Barla 2017, as in the Khronos viewer).
const mat3 XYZ_TO_REC709 = mat3(
   3.2404542, -0.9692660,  0.0556434,
  -1.5371385,  1.8760108, -0.2040259,
  -0.4985314,  0.0415560,  1.0572252) ;
vec3 fresnel0ToIor(vec3 f0){ vec3 s = sqrt(f0) ; return (vec3(1.0) + s) / (vec3(1.0) - s) ; }
vec3 iorToFresnel0V(vec3 t, float i){ vec3 r = (t - vec3(i)) / (t + vec3(i)) ; return r * r ; }
float iorToFresnel0(float t, float i){ float r = (t - i) / (t + i) ; return r * r ; }
vec3 evalSensitivity(float opd, vec3 shift){
  float phase = 2.0 * PI * opd * 1.0e-9 ;
  const vec3 val = vec3(5.4856e-13, 4.4201e-13, 5.2481e-13) ;
  const vec3 pos = vec3(1.6810e+06, 1.7953e+06, 2.2084e+06) ;
  const vec3 var = vec3(4.3278e+09, 9.3046e+09, 6.6121e+09) ;
  vec3 xyz = val * sqrt(2.0 * PI * var) * cos(pos * phase + shift) * exp(-phase * phase * var) ;
  xyz.x += 9.7470e-14 * sqrt(2.0 * PI * 4.5282e+09) * cos(2.2399e+06 * phase + shift.x) * exp(-4.5282e+09 * phase * phase) ;
  return XYZ_TO_REC709 * (xyz / 1.0685e-7) ;
}
vec3 evalIridescence(float filmIor, float cosTheta1, float thicknessNm, vec3 baseF0){
  float eta2 = mix(1.0, filmIor, smoothstep(0.0, 0.03, thicknessNm)) ;
  float sinTheta2Sq = (1.0 / (eta2 * eta2)) * (1.0 - cosTheta1 * cosTheta1) ;
  float cosTheta2Sq = 1.0 - sinTheta2Sq ;
  if(cosTheta2Sq < 0.0){ return vec3(1.0) ; }
  float cosTheta2 = sqrt(cosTheta2Sq) ;
  float R12 = F_Schlick1(iorToFresnel0(eta2, 1.0), 1.0, cosTheta1) ;
  float T121 = 1.0 - R12 ;
  float phi12 = eta2 < 1.0 ? PI : 0.0 ;
  float phi21 = PI - phi12 ;
  vec3 baseIor = fresnel0ToIor(clamp(baseF0, vec3(0.0), vec3(0.9999))) ;
  vec3 R1 = iorToFresnel0V(baseIor, eta2) ;
  vec3 R23 = R1 + (vec3(1.0) - R1) * pow5(1.0 - cosTheta2) ;
  vec3 phi23 = vec3(baseIor.r < eta2 ? PI : 0.0, baseIor.g < eta2 ? PI : 0.0, baseIor.b < eta2 ? PI : 0.0) ;
  float opd = 2.0 * eta2 * thicknessNm * cosTheta2 ;
  vec3 phi = vec3(phi21) + phi23 ;
  vec3 R123 = clamp(R12 * R23, vec3(1e-5), vec3(0.9999)) ;
  vec3 r123 = sqrt(R123) ;
  vec3 Rs = T121 * T121 * R23 / (vec3(1.0) - R123) ;
  vec3 I = R12 + Rs ;
  vec3 Cm = Rs - T121 ;
  for(int m = 1 ; m <= 2 ; m++){
    Cm *= r123 ;
    I += Cm * 2.0 * evalSensitivity(float(m) * opd, float(m) * phi) ;
  }
  return max(I, vec3(0.0)) ;
}
#endif

// ---------------------------------------------------------------- environment
bool hasSceneColorCapture(){ return (uint(pc.viewportW) & 0x80000000u) != 0u ; }
int sceneColorTexIndex(){
  if(!hasSceneColorCapture()){ return -1 ; }
  uint word = uint(pc.viewportW) & 0x7ffu ;
  return word == 0u ? -1 : int(word - 1u) ;
}
int envDiffuseTexIndex(){
  if(!hasSceneColorCapture()){ return int(uint(pc.viewportW) & 0x7ffu) ; }
  uint word = (uint(pc.viewportW) >> 11u) & 0x7ffu ;
  return word == 0u ? -1 : int(word - 1u) ;
}
int envSpecTexIndex(){
  int idx = pc.viewportH < 0 ? -1 : int(uint(pc.viewportH) & 0x7ffu) ;
  return (idx >= 0 && idx < 1024) ? idx : envDiffuseTexIndex() ;
}
vec2 dirToLatLongUv(vec3 d){
  float u = 0.5 + atan(d.x, -d.z) / (2.0 * PI) ;
  float v = 0.5 - asin(clamp(d.y, -1.0, 1.0)) / PI ;
  return vec2(u, clamp(v, 1e-5, 0.99999)) ;
}
bool envDiffuseLinear(){ return (uint(pc.viewportW) & 0x00400000u) != 0u ; }
bool envSpecLinear(){
  return pc.viewportH >= 0 && (uint(pc.viewportH) & 0x7ffu) < 1024u
    ? (uint(pc.viewportH) & 0x00400000u) != 0u : envDiffuseLinear() ;
}
vec3 sampleLatLong(int texIndex, vec3 d, float lod, bool linearSample){
  vec3 c = textureLod(texSamplers[nonuniformEXT(uint(texIndex))], dirToLatLongUv(normalize(d)), lod).rgb ;
  return linearSample ? c : srgbToLinear(c) ;
}
// Procedural sky/ground used only when no environment texture is bound.
vec3 fallbackEnv(vec3 d){
  float up = clamp(d.y * 0.5 + 0.5, 0.0, 1.0) ;
  return mix(vec3(0.10, 0.09, 0.08), mix(vec3(0.62, 0.68, 0.76), vec3(0.78, 0.86, 0.98), up), smoothstep(0.35, 0.60, up)) ;
}
// Cosine-weighted irradiance / PI, approximated by a low mip of the map
// (a 16x8 lat-long texel spans ~22 degrees).
// Buried halls see no sky: sunColor.w = -1-f scales the sky fill to f so
// lamps and occlusion carry the contrast.
float envFill(){ return scene.sunColor.w < -0.5 ? clamp(-scene.sunColor.w-1.0,0.0,1.0) : 1.0 ; }
vec3 sampleEnvDiffuse(vec3 d){
  if(scene.sunColor.w>0.5){return OVERCAST_RADIANCE;}
  int envIndex = envDiffuseTexIndex() ;
  if(envIndex < 0 || envIndex >= 1024){ return fallbackEnv(d)*envFill() ; }
  float levels = float(textureQueryLevels(texSamplers[nonuniformEXT(uint(envIndex))])) ;
  return sampleLatLong(envIndex, d, max(levels - 5.0, 0.0), envDiffuseLinear())*envFill() ;
}
// Box-filtered mips double the angular footprint per level while the GGX lobe
// width scales with alpha, so the matching level is kmax + log2(alpha), with
// kmax the level whose footprint matches a fully rough lobe.
vec3 sampleEnvSpec(vec3 d, float roughness){
  if(scene.sunColor.w>0.5){return OVERCAST_RADIANCE;}
  int envIndex = envSpecTexIndex() ;
  if(envIndex < 0 || envIndex >= 1024){ return fallbackEnv(d)*envFill() ; }
  float levels = float(textureQueryLevels(texSamplers[nonuniformEXT(uint(envIndex))])) ;
  float kmax = max(levels - 5.0, 0.0) ;
  float lod = clamp(kmax + log2(max(roughness * roughness, 1e-4)), 0.0, kmax) ;
  return sampleLatLong(envIndex, d, lod, envSpecLinear())*envFill() ;
}

float viewDistance(int id, vec2 uv, ivec2 sz);
#ifndef NY_LIT_FAST
// Screen-space refraction: the opaque scene captured before optical draws.
vec2 projectToCaptureUv(vec3 worldPos){
  vec4 clip = pc.vp * vec4(worldPos, 1.0) ;
  vec2 ndc = clip.xy / max(abs(clip.w), 1e-6) ;
  // The viewport is flipped (y = height, height = -height).
  return vec2(0.5 + 0.5 * ndc.x, 0.5 - 0.5 * ndc.y) ;
}
vec3 sampleSceneColor(int sceneIndex, vec2 uv, float roughness){
  float levels = float(textureQueryLevels(texSamplers[nonuniformEXT(uint(sceneIndex))])) ;
  float width = float(textureSize(texSamplers[nonuniformEXT(uint(sceneIndex))], 0).x) ;
  float lod = min(log2(max(width, 1.0)) * roughness, levels - 1.0) ;
  // The capture holds display-encoded, tone-mapped color.
  return srgbToLinear(textureLod(texSamplers[nonuniformEXT(uint(sceneIndex))], clamp(uv, vec2(0.0), vec2(1.0)), lod).rgb) ;
}
// For surfaces of positive curvature approximate the second interface with
// the local osculating sphere. Planar glazing retains the slab path.
vec2 volumeExitUv(vec3 N, vec3 refr, float thickness, float ior){
  vec3 dx = dFdx(vWorldPos), dy = dFdy(vWorldPos) ;
  float curvature = (dot(dFdx(N),dx) + dot(dFdy(N),dy)) /
                    max(1e-8,dot(dx,dx)+dot(dy,dy)) ;
  vec2 flatUV = projectToCaptureUv(vWorldPos + refr*thickness) ;
  int id = int(scene.targets.y)-1 ;
  if(id<0 || id>=1024 || curvature*thickness < 0.3){return flatUV;}
  float radius = min(1.0/curvature,thickness) ;
  vec3 chord = refr*(-2.0*radius*dot(refr,N)) ;
  vec3 exitPosition = vWorldPos+chord ;
  vec3 exitNormal = normalize(N*radius+chord) ;
  vec3 outgoing = refract(refr,-exitNormal,ior) ;
  vec4 origin = pc.vp*vec4(exitPosition,1.0) ;
  float dz = (pc.vp*vec4(outgoing,0.0)).w ;
  if(dz<0.08){return flatUV;}
  ivec2 sz = textureSize(texSamplers[nonuniformEXT(uint(id))],0) ;
  float distanceToWall = viewDistance(id,flatUV,sz)-origin.w ;
  if(distanceToWall<=0.0 || distanceToWall>6.0*thickness){return flatUV;}
  vec2 uv = projectToCaptureUv(exitPosition + outgoing*(distanceToWall/dz)) ;
  vec2 edge = min(uv,1.0-uv) ;
  float confidence = smoothstep(0.3,1.0,curvature*thickness)*smoothstep(0.0,0.05,min(edge.x,edge.y)) ;
  return mix(flatUV,uv,confidence) ;
}
vec3 transmittedRadiance(vec3 N, vec3 V, float thicknessWorld, float ior, float roughness){
  vec3 refr = refract(-V, N, 1.0 / ior) ;
  if(dot(refr, refr) < 1e-8){ refr = -V ; }
  refr = normalize(refr) ;
  int sceneIndex = sceneColorTexIndex() ;
  if(sceneIndex >= 0 && sceneIndex < 1024){
    vec2 uv = volumeExitUv(N,refr,thicknessWorld,ior) ;
    // When the opaque radiance buffer is available, avoid tone mapping a
    // previously tone-mapped background a second time.
    int id = int(scene.probes.x)-1 ;
    if(id>=0 && id<1024 && viewDistance(int(scene.targets.y)-1,uv,textureSize(texSamplers[nonuniformEXT(uint(id))],0))<1e5){
      vec3 rgb = textureLod(texSamplers[nonuniformEXT(uint(id))],uv,roughness*10.0).rgb ;
      return rgb/max(1.0-rgb,vec3(0.01)) ;
    }
    return sampleSceneColor(sceneIndex, uv, roughness) ;
  }
  return sampleEnvSpec(refr, roughness) ;
}
#endif

// ---------------------------------------------------------------- lighting
struct Surface {
  vec3 N ;
  vec3 V ;
  float NoV ;
  vec3 diffuseColor ;
  vec3 F0 ;
  vec3 F90 ;
  vec3 dielectricF0 ;     // dielectric layer reflectance (diffuse energy split)
  float dielectricF90 ;
  float metallic ;
  float alpha ;
  float specularWeight ;
  vec3 energyComp ;       // multiple-scattering compensation of the GGX lobe
  float transmission ;
  float diffuseTransmission ;
  vec3 diffuseTransmissionColor ;
  vec3 volumeTransmittance ;
  float iridescence ;
  vec3 iridescenceF ;
  float clearcoat ;
  vec3 coatN ;
  float coatAlpha ;
  vec3 sheenColor ;
  float sheenRoughness ;
  float sheenScale ;      // base-layer energy left after the sheen lobe
  float anisotropy ;
  vec3 anisoT ;
  vec3 anisoB ;
} ;

vec3 surfaceFresnel(Surface s, float VoH){
  vec3 F = F_Schlick(s.F0, s.F90, VoH) ;
#ifndef NY_LIT_FAST
  F = mix(F, s.iridescenceF, s.iridescence) ;
#endif
  return F ;
}
vec3 dielectricFresnel(Surface s, float VoH){
  vec3 F = F_Schlick(s.dielectricF0, vec3(s.dielectricF90), VoH) ;
#ifndef NY_LIT_FAST
  F = mix(F, s.iridescenceF, s.iridescence) ;
#endif
  return F ;
}

// Radiance reflected toward V by one punctual light of the given irradiance.
vec3 evalPunctual(Surface s, vec3 L, vec3 irradiance){
#if defined(NY_LIT_FAST) && !defined(NY_VK_BRANCHLESS_OFF)
  // Core metallic/roughness variant: no divergent hemisphere branch.
  // Material-extension branches remain in the full shader; do not perform
  // unsupported texture reads or speculative extension calculations.
  float NoL = dot(s.N, L);
  bool front = NoL > 0.0;
  float nL = max(NoL, 0.0);
  vec3 h = L + s.V;
  vec3 H = normalize(mix(vec3(0.0,0.0,1.0), h, bvec3(dot(h,h) > 0.0)));
  float NoH = sat1(dot(s.N,H));
  float VoH = sat1(dot(s.V,H));
  vec3 F = surfaceFresnel(s,VoH);
  float DV = D_GGX(NoH,s.alpha)*V_Smith(s.NoV,nL,s.alpha);
  vec3 spec = F*DV*s.energyComp;
  vec3 diffuse = s.diffuseColor/PI;
  vec3 Fd = dielectricFresnel(s,VoH);
  float opaque = 1.0-s.transmission;
  vec3 color = ((vec3(1.0)-Fd*s.specularWeight)*diffuse*opaque*s.sheenScale+spec)*nL;
  return mix(vec3(0.0),color,bvec3(front))*irradiance;
#else
  vec3 N = s.N ;
  float NoL = dot(N, L) ;
  vec3 color = vec3(0.0) ;
  if(NoL > 0.0){
    vec3 H = normalize(L + s.V) ;
    float NoH = sat1(dot(N, H)) ;
    float VoH = sat1(dot(s.V, H)) ;
    vec3 F = surfaceFresnel(s, VoH) ;
    float DV ;
#ifndef NY_LIT_FAST
    if(s.anisotropy > 0.0){
      float at = mix(s.alpha, 1.0, s.anisotropy * s.anisotropy) ;
      DV = D_GGX_Aniso(NoH, dot(s.anisoT, H), dot(s.anisoB, H), at, s.alpha) *
           V_GGX_Aniso(NoL, s.NoV, dot(s.anisoT, s.V), dot(s.anisoB, s.V), dot(s.anisoT, L), dot(s.anisoB, L), at, s.alpha) ;
    } else
#endif
    {
      DV = D_GGX(NoH, s.alpha) * V_Smith(s.NoV, NoL, s.alpha) ;
    }
    vec3 spec = F * DV * s.energyComp ;
    vec3 diffuse = s.diffuseColor / PI ;
    vec3 Fd = dielectricFresnel(s, VoH) ;
    float opaque = 1.0 - s.transmission ;
#ifndef NY_LIT_FAST
    opaque *= 1.0 - s.diffuseTransmission ;
#endif
    color = ((vec3(1.0) - Fd * s.specularWeight) * diffuse * opaque * s.sheenScale + spec) * NoL ;
#ifndef NY_LIT_FAST
    if(dot(s.sheenColor, s.sheenColor) > 0.0){
      color += s.sheenColor * D_Charlie(NoH, s.sheenRoughness) * V_Neubelt(s.NoV, NoL) * NoL ;
    }
#endif
  }
#ifndef NY_LIT_FAST
  // Diffuse transmission: Lambertian BTDF lit from behind the surface.
  float NoLback = dot(-N, L) ;
  if(s.diffuseTransmission > 0.0 && NoLback > 0.0){
    color += s.diffuseTransmission * (1.0 - s.transmission) * s.sheenScale * s.diffuseTransmissionColor *
             (1.0 - s.metallic) / PI * NoLback ;
  }
  if(s.clearcoat > 0.0){
    float cNoV = sat1(dot(s.coatN, s.V)) ;
    float cNoL = dot(s.coatN, L) ;
    vec3 H = normalize(L + s.V) ;
    float cVoH = sat1(dot(s.V, H)) ;
    float Fc = F_Schlick1(0.04, 1.0, cVoH) ;
    float coatView = F_Schlick1(0.04, 1.0, cNoV) ;
    color *= 1.0 - s.clearcoat * coatView ;
    if(cNoL > 0.0){
      color += s.clearcoat * Fc * D_GGX(sat1(dot(s.coatN, H)), s.coatAlpha) * V_Smith(max(cNoV, 1e-4), cNoL, s.coatAlpha) * cNoL ;
    }
  }
#endif
  return color * irradiance ;
#endif
}

// The packed depths travel through the same UNORM copy path as transmission.
// Fetch individual texels before comparison so interpolation cannot cross byte carries.
vec3 packDepth(float z){
  uint bits = uint(clamp(z,0.0,1.0)*16777215.0 + 0.5) ;
  return vec3((bits>>16u)&255u, (bits>>8u)&255u, bits&255u) / 255.0 ;
}
float depthAt(int id, ivec2 pixel){
  vec3 b = texelFetch(texSamplers[nonuniformEXT(uint(id))], pixel, 0).rgb ;
  return dot(b, vec3(65536.0,256.0,1.0)) * (255.0 / 16777215.0) ;
}
// Cascades share one atlas: three full resolution depth tiles
// followed by matching second-moment tiles. No filter can cross tile edges.
float atlasDepth(int id,ivec2 pixel,ivec2 extent,int row){
  return texelFetch(texSamplers[nonuniformEXT(uint(id))],clamp(pixel,ivec2(0),extent-1)+ivec2(0,row),0).r;
}
float sunDepth(int id,int row,vec2 size,vec2 px){
  if(row<0) return depthAt(id,ivec2(px));
  return atlasDepth(id,ivec2(px),ivec2(size),row);
}
#include "sunfilter.glsl"
vec2 atlasMoments(int id,vec2 center,ivec2 extent,int row,int planeHeight){
  vec2 p=center-0.5; ivec2 a=ivec2(floor(p)); vec2 f=fract(p);
  vec2 m=vec2(0);
  for(int y=0;y<2;y++) for(int x=0;x<2;x++){
    ivec2 q=a+ivec2(x,y);
    float weight=(x==0?1.0-f.x:f.x)*(y==0?1.0-f.y:f.y);
    m+=weight*vec2(atlasDepth(id,q,extent,row),atlasDepth(id,q,extent,row+planeHeight));
  }
  return m;
}
#include "suncascade.glsl"
float cascadeVisibility(int cascade,vec3 world,vec3 plane,vec3 L){
  int id=int(scene.shadowAtlas.x)-1;
  ivec2 full=ivec2(scene.shadowAtlas.yz);
  // Six rows of tiles: all three cascades at full size. A binary built
  // before that keeps a quarter size far tile (2*(2h+(h+3)/4) rows).
  // Without the variance method only its first three rows exist.
  int atlasHeight=textureSize(texSamplers[nonuniformEXT(uint(id))],0).y, planeHeight=atlasHeight/2;
  // gl/lit.ny replaces the next line by its exact text.
  bool quarter=planeHeight!=3*full.y;
  if(atlasHeight==3*full.y) quarter=false;
  ivec2 sz=cascade==2&&quarter?(full+3)/4:full;
  int row=cascade==0?0:cascade==1?full.y:2*full.y;
  mat4 lightVP=cascade==0?scene.shadowNearVP:cascade==1?scene.shadowMidVP:scene.sunVP;
  vec3 q; vec2 center; float texelDepth,bias;
  if(!sunTileSetup(lightVP,vec2(sz),world,plane,L,q,center,texelDepth,bias)) return -1.0;
  if(abs(scene.shadowAtlas.w)>1.5){
    vec2 moment=atlasMoments(id,center,sz,row,planeHeight);
    float delta=q.z-bias-moment.x;
    if(delta<=0.0) return 1.0;
    float variance=max(moment.y-moment.x*moment.x,clamp(0.16*texelDepth*texelDepth,6e-8,2e-6));
    float bound=variance/(variance+delta*delta);
    return clamp((bound-0.2)/0.8,0.0,1.0);
  }
  return sunTileFilter(id,row,vec2(sz),lightVP,plane,L,center,q.z-bias,scene.shadowOptions.x);
}
float cascadedSunVisibility(vec3 geomNormal,vec3 L){
  vec4 cam=pc.vp*vec4(vWorldPos,1);
  float depth=scene.shadowAtlas.w>0.0?cam.w:cam.z/max(cam.w,1e-8);
  // 160 m, as FAR_METRES in lighting/cascades.ny.
  return sunCascades(vWorldPos,geomNormal,L,depth,scene.shadowSplits,
                     scene.shadowAtlas.w>0.0 ? 160.0*scene.params.x : 0.0);
}
float sunMapVisibility(vec3 geomNormal, vec3 L){
  if(scene.shadowAtlas.x>0.5 && scene.shadowAtlas.x<=1024.0 && abs(scene.shadowAtlas.w)>0.5){
    float visibility=cascadedSunVisibility(geomNormal,L);
    if(visibility>=0.0) return visibility;
  }
  int id = int(scene.targets.x)-1 ;
  if(id < 0 || id >= 1024){ return 1.0 ; }
  vec3 q = (scene.sunVP * vec4(vWorldPos,1.0)).xyz ;
  vec2 uv = q.xy * vec2(0.5,-0.5) + 0.5 ;
  if(any(lessThanEqual(uv,vec2(0))) || any(greaterThanEqual(uv,vec2(1))) || q.z<0.0 || q.z>1.0){return 1.0;}
  ivec2 sz = textureSize(texSamplers[nonuniformEXT(uint(id))], 0) ;
  // Extrapolate the receiver plane to each tap before comparison. The
  // slope in UV follows from the three rows of the orthographic light basis.
  vec3 plane = cross(dFdx(vWorldPos),dFdy(vWorldPos)) ;
  plane = dot(plane,plane)>1e-14 ? normalize(plane) : geomNormal ;
  if(dot(plane,L)<0.0){plane = -plane;}
  vec3 n = mat3(scene.sunVP)*plane ;
  mat3 rows=transpose(mat3(scene.sunVP));
  float depthScale=length(rows[2]), row0Length=length(rows[0]);
  vec2 slope = n.xy*vec2(1.0,-1.0)*(2.0*depthScale
                / max(dot(plane,L),0.12)) / pow(row0Length,2.0) ;
  vec2 center = uv*vec2(sz) ;
  if(scene.shadowOptions.x>0.0){
    float spread=tan(radians(0.5*scene.shadowOptions.x))*0.5*row0Length*float(sz.x)/max(depthScale,1e-6);
    return filteredSun(id,-1,vec2(sz),center,q.z-0.34/float(min(sz.x,sz.y)),slope/vec2(sz),spread);
  }
  return filteredSun(id,-1,vec2(sz),center,q.z-0.34/float(min(sz.x,sz.y)),slope/vec2(sz),0.0);
}
float sunVisibility(vec3 geomNormal,vec3 L){
  float v=sunMapVisibility(geomNormal,L);
  int quality=int(scene.shadowOptions.z)>>2;
  int depth=int(scene.targets.y)-1;
  if(quality==0 || v<=0.2 || depth<0 || depth>=1024 ||
     (scene.shadowAtlas.x<0.5 && scene.targets.x<0.5)) return v;
  ivec2 extent=textureSize(texSamplers[nonuniformEXT(uint(depth))],0);
  return min(v,traceSunContact(pc.vp,vWorldPos,geomNormal,L,max(scene.params.x,0.0001),
                               quality*8,depth,extent,-1.0));
}
float viewDepthEncoded(int id, ivec2 px, ivec2 sz){
  vec2 rg = round(texelFetch(texSamplers[nonuniformEXT(uint(id))],clamp(px,ivec2(0),sz-1),0).rg*255.0);
  return dot(rg,vec2(256.0,1.0))/65535.0;
}
float viewDistance(int id, vec2 uv, ivec2 sz){
  ivec2 px = clamp(ivec2(uv*vec2(sz)),ivec2(0),sz-1) ;
  float d = viewDepthEncoded(id,px,sz) ;
  return d / max(1.0-d,0.0000001) ;
}
float rayDepth(int depth,vec2 uv,ivec2 extent){return viewDistance(depth,uv,extent);}
vec3 reflectSceneLinear(vec3 ray, float roughness, vec3 fallback){
  int depth = int(scene.targets.y)-1 ;
  int color = int(scene.probes.x)-1 ;
  if(depth<0 || color<0 || depth>=1024 || color>=1024){return fallback;}
  vec4 start = pc.vp*vec4(vWorldPos,1.0) ;
  vec4 delta = pc.vp*vec4(ray*max(0.0001,scene.params.x),0.0) ;
  ivec2 sz = textureSize(texSamplers[nonuniformEXT(uint(depth))],0) ;
  bool freeSpace = false ;
  float last = 0.0 ;
  // Increasing step length bounds cost with distance. Require an initial
  // free sample so grazing rays do not reflect the originating surface.
  for(int i=1;i<=32;i++){
    float t = float(i)*(0.018+float(i)*0.006) ;
    vec4 clip = start + t*delta ;
    if(clip.w<=0.0){break;}
    vec2 uv = clip.xy/clip.w*vec2(0.5,-0.5)+0.5 ;
    vec2 edge = min(uv,1.0-uv) ;
    float margin = min(edge.x,edge.y) ;
    if(margin<=0.0){break;}
    float gap = clip.w-viewDistance(depth,uv,sz) ;
    if(gap < -0.01*scene.params.x){freeSpace=true;}
    if(freeSpace && gap>=0.0){
      if(gap > (0.12+2.0*(t-last))*scene.params.x){break;}
      // Refine the first crossing without blurring adjacent silhouettes.
      for(int k=0;k<4;k++){
        float mid = 0.5*(last+t) ;
        vec4 q = start+delta*mid ;
        vec2 sampleUV = q.xy/q.w*vec2(0.5,-0.5)+0.5 ;
        if(q.w<viewDistance(depth,sampleUV,sz)){last=mid;}
        else{t=mid;uv=sampleUV;}
      }
      float lod = clamp(log2(max(1.0,float(sz.x)*roughness*roughness*t*scene.params.x/clip.w)),0.0,7.0) ;
      vec3 compressed = textureLod(texSamplers[nonuniformEXT(uint(color))],uv,lod).rgb ;
      float weight = smoothstep(0.0,0.04,margin)*(1.0-smoothstep(0.22,0.44,roughness)) ;
      return mix(fallback,compressed/max(1.0-compressed,vec3(0.01)),weight) ;
    }
    last = t ;
  }
  return fallback ;
}

// The compute pass stores the minimum encoded view depth of each
// ceil-divided cell. Level zero is the original prepass; higher levels
// occupy successive row bands in a single R32F image. Min reduction
// permits skipping a whole cell only when the entire ray segment is
// in front of its closest surface, so thin occluders cannot disappear.
float screenMinDepth(int atlas, int source, ivec2 cell, int level, ivec2 extent){
  if(level==0) return viewDepthEncoded(source,cell,extent);
  int row=0;
  for(int l=1;l<level;l++) {
    int stepSize=1<<l;
    row+=(extent.y+stepSize-1)/stepSize;
  }
  return texelFetch(texSamplers[nonuniformEXT(uint(atlas))],cell+ivec2(0,row),0).r;
}
float rayViewW(float s,float invStart,float invEnd){
  return 1.0/max(mix(invStart,invEnd,s),1e-8);
}
bool traceScreenHiZ(vec3 ray,int depth,int atlas,ivec2 extent,out vec2 hitUv,out float hitTravel){
  float scale=max(scene.params.x,0.0001);
  vec4 origin=pc.vp*vec4(vWorldPos,1.0);
  vec4 direction=pc.vp*vec4(ray*scale,0.0);
  // Clip a camera-facing ray before it crosses the eye. A perspective
  // ray has reciprocal clip-W linear in its screen-space parameter.
  if(origin.w<=0.0 || length(transpose(pc.vp)[3].xyz)<1e-6) return false;
  float startT=0.024, endT=6.72;
  if(direction.w<0.0) endT=min(endT,(origin.w-max(0.001,origin.w*0.002))/-direction.w);
  if(endT<=startT) return false;
  vec4 a=origin+direction*startT, b=origin+direction*endT;
  if(a.w<=0.0 || b.w<=0.0) return false;
  vec2 p0=(a.xy/a.w*vec2(0.5,-0.5)+0.5)*vec2(extent);
  vec2 p1=(b.xy/b.w*vec2(0.5,-0.5)+0.5)*vec2(extent);
  vec2 dp=p1-p0;
  float span=max(abs(dp.x),abs(dp.y));
  if(span<1.5) return false;
  float eps=0.002/span;
  float s=1.25/span;
  float invStart=1.0/a.w, invEnd=1.0/b.w;
  int top=min(6,int(ceil(log2(float(max(extent.x,extent.y))))));
  int level=top;
  bool freeSpace=false;
  for(int step=0;step<192 && s<1.0;step++) {
    vec2 p=p0+dp*s;
    if(any(lessThan(p,vec2(0)))||any(greaterThanEqual(p,vec2(extent)))) return false;
    int cellSize=1<<level;
    ivec2 cell=ivec2(floor(p/float(cellSize)));
    vec2 lower=vec2(cell*cellSize), upper=min(lower+float(cellSize),vec2(extent));
    vec2 boundary=mix(lower,upper,greaterThan(dp,vec2(0)));
    float sx=abs(dp.x)>1e-6 ? (boundary.x-p0.x)/dp.x : 1e20;
    float sy=abs(dp.y)>1e-6 ? (boundary.y-p0.y)/dp.y : 1e20;
    float exitS=min(1.0,max(s+eps,min(sx,sy)));
    float w0=rayViewW(s,invStart,invEnd), w1=rayViewW(exitS,invStart,invEnd);
    float nearDepth=screenMinDepth(atlas,depth,cell,level,extent);
    float farRay=max(w0,w1);
    if(nearDepth>=1.0 || farRay/(1.0+farRay)<nearDepth-1.0/65535.0) {
      freeSpace=true;
      s=exitS+eps;
      level=min(top,level+1);
      continue;
    }
    if(level>0) { level--; continue; }
    float surface=nearDepth/max(1.0-nearDepth,1e-7);
    float g0=w0-surface, g1=w1-surface;
    float depthError=1.5*(1.0+surface)*(1.0+surface)/65535.0;
    if(g0<-max(0.01*scale,depthError)) freeSpace=true;
    if(freeSpace && max(g0,g1)>=0.0) {
      // Refine a crossing in the pixel with perspective-correct depth.
      // A large depth discontinuity is an occluded ray, not a reflection.
      float thickness=0.12*scale+depthError;
      if(g0>thickness) return false;
      float hitS=s;
      if(g0<0.0 && g1>=0.0) {
        float lo=s,hi=exitS;
        for(int k=0;k<6;k++){
          float mid=0.5*(lo+hi);
          if(rayViewW(mid,invStart,invEnd)<surface) lo=mid;
          else hi=mid;
        }
        hitS=hi;
      }
      hitUv=(p0+dp*hitS)/vec2(extent);
      float worldFraction=hitS*a.w/mix(b.w,a.w,hitS);
      hitTravel=mix(startT,endT,worldFraction);
      return true;
    }
    if(g1<-max(0.01*scale,depthError)) freeSpace=true;
    s=exitS+eps;
    if(freeSpace) level=min(top,level+1);
  }
  return false;
}
vec3 reflectScene(vec3 ray,float roughness,vec3 fallback){
  int depth=int(scene.targets.y)-1, color=int(scene.probes.x)-1;
  int atlas=int(scene.shadowOptions.y)-1;
  if(depth<0||color<0||depth>=1024||color>=1024) return fallback;
  if(atlas<0||atlas>=1024) return reflectSceneLinear(ray,roughness,fallback);
  ivec2 extent=textureSize(texSamplers[nonuniformEXT(uint(depth))],0);
  vec2 uv; float travel;
  if(!traceScreenHiZ(ray,depth,atlas,extent,uv,travel)) return fallback;
  vec2 edge=min(uv,1.0-uv);
  float margin=min(edge.x,edge.y);
  vec4 clip=pc.vp*vec4(vWorldPos+ray*travel*max(scene.params.x,0.0001),1.0);
  float lod=clamp(log2(max(1.0,float(extent.x)*roughness*roughness*travel*scene.params.x/max(clip.w,0.001))),0.0,7.0);
  vec3 compressed=textureLod(texSamplers[nonuniformEXT(uint(color))],uv,lod).rgb;
  float weight=smoothstep(0.0,0.04,margin)*(1.0-smoothstep(0.22,0.44,roughness));
  return mix(fallback,compressed/max(1.0-compressed,vec3(0.01)),weight);
}
// Integral of sin(theta) * cos(theta - normalAngle) over one side
// of a view-aligned slice. The horizon is measured from the view ray.
float sliceIntegral(float h, float angle) {
  return 0.25 * (cos(angle) - cos(2.0*h-angle) + 2.0*h*sin(angle));
}

// A resolved depth along a silhouette can lie in empty space between
// two surfaces. One such pixel must not become an entire slice's horizon.
// Test support along the sample ray only for taps that would darken it.
bool supportedDepth(int id, vec2 uv, ivec2 size, vec2 axis, float z, float tolerance) {
  vec2 stepUV=round(axis*1.5)/vec2(size);
  float a=viewDistance(id,uv-stepUV,size);
  float b=viewDistance(id,uv+stepUV,size);
  return min(abs(a-z),abs(b-z))<=tolerance;
}

// RGB is incoming diffuse radiance from visible occluders, A is visibility.
// The depth pass stores clip W, so reconstruct ray differentials from the
// projection rows. A docked viewport has a shifted principal point, so
// neither X nor Y is necessarily perpendicular to the forward axis.
vec4 screenLight(vec3 N, vec3 V, bool bounce) {
  int id = int(scene.targets.y)-1;
  int color = int(scene.probes.x)-1;
  bool gather = bounce && color>=0 && color<1024 && scene.probes.y>0.0;
  if(id<0 || id>=1024 || (scene.targets.z<=0.0 && !gather) || length(transpose(pc.vp)[3].xyz)<1e-6)
    return vec4(0,0,0,1);
  // A smooth vertex normal can tilt behind its own triangle (e.g. bevels).
  // Match the horizon to the actual receiver plane, leaving the BRDF smooth.
  vec3 plane = cross(dFdx(vWorldPos),dFdy(vWorldPos));
  if(dot(plane,plane)>1e-24) N = normalize(dot(plane,V)<0.0 ? -plane : plane);
  ivec2 size = textureSize(texSamplers[nonuniformEXT(uint(id))],0);
  vec2 invSize = 1.0 / vec2(size);
  float depth = 1.0 / max(gl_FragCoord.w,1e-7);
  mat4 rows = transpose(pc.vp);
  vec3 forward = rows[3].xyz;
  vec3 right = cross(rows[1].xyz,forward);
  vec3 up = cross(forward,rows[0].xyz);
  float det = dot(rows[0].xyz,right);
  if(abs(det)<1e-8) return vec4(0,0,0,1);
  vec2 ndc = gl_FragCoord.xy*invSize*vec2(2.0,-2.0)+vec2(-1,1);
  vec3 ray = (ndc.x*right+ndc.y*up+cross(rows[0].xyz,rows[1].xyz))/det;
  vec3 dx = right*(2.0*invSize.x/det);
  vec3 dy = up*(-2.0*invSize.y/det);
  V = -normalize(ray);
  if(dot(N,V)<0.0) N = -N;
  float radius = scene.probes.w * max(scene.params.x,0.0001);
  float bias = max(0.007*radius,0.8*(1.0+depth)*(1.0+depth)/65535.0);
  float visibility = 0.0;
  float full = 0.0;
  float horizonOcclusion = 0.0;
  float horizonFull = 0.0;
  int aoMethod=int(scene.shadowOptions.z)&3;
  float sampleOcclusion=0.0;
  // SSAO samples a disk in the projected hemisphere and sums
  // distance/cosine-weighted occluders independently of their order.
  if(aoMethod==0 && scene.targets.z>0.0) {
    for(int i=0;i<16;i++){
      float radial=(float(i/4)+1.0)/4.0;
      float phi=2.0*PI*float(i%4)/4.0+float(i/4)*0.63;
      vec2 axis=vec2(cos(phi),sin(phi));
      vec3 stepRay=dx*axis.x+dy*axis.y;
      float span=clamp(radius/(depth*length(stepRay)),2.0,96.0);
      vec2 delta=round(axis*(1.0+(span-1.0)*radial*radial));
      vec2 uv=(gl_FragCoord.xy+delta)*invSize;
      if(any(lessThan(uv,vec2(0)))||any(greaterThanEqual(uv,vec2(1)))) continue;
      float z=viewDistance(id,uv,size);
      if(z<=0.0||abs(z-depth)>radius) continue;
      vec3 offset=(z-depth)*ray+z*(dx*delta.x+dy*delta.y);
      float len=length(offset);
      if(len<=bias||len>=radius||dot(N,offset)<=bias+0.14*len) continue;
      if(!supportedDepth(id,uv,size,axis,z,max(4.0*bias,5.0*z*length(stepRay)))) continue;
      sampleOcclusion+=max(0.0,(dot(N,offset)-bias)/len-0.14)*(1.0-len/radius)/0.86;
    }
    sampleOcclusion=clamp(sampleOcclusion/8.0,0.0,1.0);
    if(!gather) return vec4(0,0,0,clamp(1.0-scene.targets.z*sampleOcclusion,0.0,1.0));
  }
  // Contact AO and colour transport have different support. Keep the
  // near taps for grounding. The last tap otherwise lies at zero weight.
  float bounceRadius=gather ? 2.8*radius : radius;
  vec3 incoming = vec3(0);
  const int slices = 3;
  for(int s=0; s<slices; ++s) {
    float a = PI*(float(s)+0.25)/float(slices);
    vec2 axis = vec2(cos(a),sin(a));
    vec3 stepRay = dx*axis.x+dy*axis.y;
    vec3 tangent = normalize(stepRay - V*dot(stepRay,V));
    vec2 projected = vec2(max(0.0001,dot(N,V)),dot(N,tangent));
    float weight = length(projected);
    float tilt = atan(projected.y,projected.x);
    float span = clamp(radius/(depth*length(stepRay)),2.0,96.0);
    for(int side=0; side<2; ++side) {
      float signSide = side==0 ? 1.0 : -1.0;
      float angle = signSide*tilt;
      float horizon = PI*0.5+angle, lightHorizon=horizon;
      full += weight*sliceIntegral(horizon,angle);
      // Near-to-far traversal. Only a new horizon can cover solid angle.
      for(int tap=1; tap<=4; ++tap) {
        float t = float(tap)*0.25;
        float reach=tap==4 && gather ? min(144.0,span*1.35) : 1.0+(span-1.0)*t*t;
        vec2 delta = round(axis*signSide*reach);
        vec2 uv = (gl_FragCoord.xy+delta)*invSize;
        if(any(lessThan(uv,vec2(0))) || any(greaterThanEqual(uv,vec2(1)))) break;
        float z = viewDistance(id,uv,size);
        if(z<=0.0 || abs(z-depth)>bounceRadius) continue;
        vec3 offset = (z-depth)*ray + z*(dx*delta.x+dy*delta.y);
        float len = length(offset);
        // Angle bias: a tap within ~8 degrees of the receiver plane is the
        // receiver itself seen through depth quantisation and the rounded
        // tap grid. Counting it left dotted dark lines on flat slab faces.
        if(len<=bias || len>=bounceRadius || dot(N,offset)<=bias+0.14*len) continue;
        vec3 dir = normalize(offset-bias*N);
        float theta = acos(clamp(dot(V,dir),-1.0,1.0));
        float lightTheta=mix(theta,PI*0.5+angle,smoothstep(0.20*bounceRadius,bounceRadius,len));
        theta=mix(theta,PI*0.5+angle,smoothstep(0.35*radius,radius,len));
        if(theta>=horizon && (!gather || lightTheta>=lightHorizon)) continue;
        if(!supportedDepth(id,uv,size,axis,z,max(4.0*bias,5.0*z*length(stepRay)))) continue;
        if(gather && lightTheta<lightHorizon) {
          float cover=max(0.0,sliceIntegral(lightHorizon,angle)-sliceIntegral(lightTheta,angle));
          vec3 encoded=textureLod(texSamplers[nonuniformEXT(uint(color))],uv,0.0).rgb;
          vec3 radiance=encoded/max(vec3(0.01),1.0-encoded);
          // Limit specular fireflies by peak luminance without changing hue.
          float peak=max(radiance.r,max(radiance.g,radiance.b));
          incoming+=radiance*(cover*weight/max(1.0,peak/4.0));
          lightHorizon=lightTheta;
        }
        horizon=min(horizon,theta);
      }
      visibility += weight*sliceIntegral(horizon,angle);
      // HBAO integrates the sine elevation between the tangent and
      // highest occluder. GTAO uses the cosine-weighted slice integral.
      float tangentH=PI*0.5+angle;
      horizonOcclusion+=weight*max(0.0,cos(horizon)-cos(tangentH));
      horizonFull+=weight*(1.0-cos(tangentH));
    }
  }
  float norm = 1.0/max(full,1e-4);
  float obscurance=aoMethod==0 ? sampleOcclusion :
       (aoMethod==1 ? horizonOcclusion/max(horizonFull,1e-4) : 1.0-visibility*norm);
  float ao = clamp(1.0-scene.targets.z*obscurance,0.0,1.0);
  return vec4(incoming*norm*scene.probes.y,ao);
}
vec3 glowRadiance(){
  int id = int(scene.targets.y)-1 ;
  if(id<0 || id>=1024 || scene.targets.w<=0.0){return vec3(0);}
  vec2 uv = gl_FragCoord.xy / vec2(textureSize(texSamplers[nonuniformEXT(uint(id))],0)) ;
  float energy = textureLod(texSamplers[nonuniformEXT(uint(id))],uv,3.0).b*0.45
               + textureLod(texSamplers[nonuniformEXT(uint(id))],uv,4.0).b*0.35
               + textureLod(texSamplers[nonuniformEXT(uint(id))],uv,5.0).b*0.20 ;
  return vec3(energy*scene.targets.w) ;
}
// Base-color virtual textures reuse the ordinary material's tail ID on the
// CPU. Bit 23 selects the page-table descriptor instead. Row zero stores
// atlas/tail IDs and geometry, so no additional material ABI is required.
vec4 virtualBaseLevel(uint table, uint atlas, uint tail, int baseGrid, int tailMip, int side, vec2 uv, int level){
  int grid = baseGrid, offset = 0;
  for(int l=0; l<level && l<tailMip; ++l){ offset += grid*grid; grid >>= 1; }
  for(int l=level; l<tailMip; ++l){
    vec2 p = uv * float(grid*128);
    ivec2 page = min(ivec2(floor(p/128.0)), ivec2(grid-1));
    int id = offset + page.y*grid + page.x;
    vec4 entry = texelFetch(texSamplers[nonuniformEXT(table)], ivec2(id%baseGrid, 1+id/baseGrid), 0);
    if(entry.a > 0.5){
      ivec2 slot = ivec2(round(entry.rg*255.0));
      vec2 physical = (vec2(slot*130)+1.0+p-vec2(page*128))/float(side*130);
      return textureLod(texSamplers[nonuniformEXT(atlas)], physical, 0.0);
    }
    offset += grid*grid; grid >>= 1;
  }
  return textureLod(texSamplers[nonuniformEXT(tail)], uv, float(max(0,level-tailMip)));
}
vec4 virtualBaseSample(uint table, vec2 uv){
  uvec4 ids = uvec4(round(texelFetch(texSamplers[nonuniformEXT(table)], ivec2(0,0), 0)*255.0));
  ivec3 cfg = ivec3(round(texelFetch(texSamplers[nonuniformEXT(table)], ivec2(1,0), 0).rgb*255.0));
  uint atlas = ids.x | (ids.y<<8u), tail = ids.z | (ids.w<<8u);
  vec2 texel = uv * float(cfg.x*128);
  float footprint = max(length(dFdx(texel)),length(dFdy(texel)));
  float lod = clamp(log2(max(footprint,1.0)),0.0,float(cfg.y+7));
  int lower = int(floor(lod)), upper = min(lower+1,cfg.y+7);
  uv = clamp(uv,vec2(0.0),vec2(1.0));
  // Both hardware sRGB decode and the mip blend operate in linear light.
  return mix(virtualBaseLevel(table,atlas,tail,cfg.x,cfg.y,cfg.z,uv,lower),
             virtualBaseLevel(table,atlas,tail,cfg.x,cfg.y,cfg.z,uv,upper),fract(lod));
}
#if defined(NY_BLOCK_WORLD) || defined(NY_GL)
#include "air.glsl"
#ifdef NY_BLOCK_WORLD
// Words pushed once for the whole block world (renderer.block_view).
#define CLOUD_NOISE texSamplers[nonuniformEXT(pc.bsdf0Packed&1023u)]
#define CLOUD_SHOWERS
#define CLOUD_MOON skyMoon(scene.sun)
#include "clouds.glsl"
bool deckReady(){ return (pc.bsdf0Packed&0xffffu)<1024u; }
float localCloud(vec2 p,float t,float cover){
  return (pc.bsdf3Packed&8192u)!=0u ? mix(cover,1.,stormCell(p,t)) : cover;
}
bool stormCells(){ return (pc.bsdf3Packed&8192u)!=0u; }
float blockReach(){ return float(pc.bsdf3Packed>>24)*512.; }
bool blockRoofed(){ return (pc.bsdf3Packed&1u)!=0u; }
float blockSnow(){ return (pc.bsdf3Packed&2u)!=0u ? 1. : 0.; }
#else
bool stormCells(){ return false; }
float blockReach(){ return 5000.; }
bool blockRoofed(){ return true; }
float blockSnow(){ return 0.; }
#endif
// Air between the eye and a face: thin everywhere, with a mist that lies in
// the valleys and thins with height, thick and grey in the rain.
float blockAir(float dist,float up,float eyeY,float storm){
  float run=max(dist-23.,0.),h=max(eyeY+8.,0.)/150.,s=up*run/150.;
  float mist=exp(-h)*(abs(s)<.01 ? 1. : (1.-exp(-clamp(s,-12.,40.)))/clamp(s,-12.,40.));
  float thick=run*(mix(.000050,.00042,storm)+mix(.00048,.0016,storm)*min(mist,3.));
#ifdef NY_BLOCK_WORLD
  const float densities[4]=float[4](.46,1.,1.72,2.65);
  thick*=densities[(pc.bsdf3Packed>>14u)&3u];
#endif
  // From high up most of the way leads through thin air.
  thick*=mix(1.,.22,smoothstep(650.,5500.,eyeY));
  float reach=blockReach();
  return max(1.-exp(-thick),smoothstep(.84,.99,dist/reach));
}
// Crystals of one country share a colour: cyan, amber or rose.
vec3 crystalTint(vec3 p){
  float k=sin(p.x*.0171+1.3*sin(p.z*.0113))+sin(p.z*.0147+p.y*.02-1.1*sin(p.x*.0091));
  return mix(mix(vec3(.11,.76,1.),vec3(1.,.50,.10),smoothstep(.10,.34,k)),vec3(1.,.20,.58),smoothstep(.10,.34,-k-.35));
}
// Opaque greedy faces. UV carries the palette index and shelter class.
// Vertex colour retains the four independently occluded corners, so the
// same geometry also has a useful appearance in simple colour renderers.
float blockNoise(vec3 cell){
  vec3 p=fract(cell*vec3(.1031,.11369,.13787));
  p+=dot(p,p.yzx+19.19);
  return fract((p.x+p.y)*p.z)-.5;
}
// The face of river, lake and sea, from above (kind 20) and below (21).
// With the finished picture behind it the ray is bent by Snell's law and
// read where it lands, so the bed, the banks and any body in the water are
// the real ones; previews without that picture paint a bed of their own.
vec3 swell(vec2 q,float t,float fine){
  // Six crossing waves, height and slope. Short ones fade with the pixel.
  vec3 w=vec3(0.);
  const vec4 wave[6]=vec4[6](vec4(.62,.31,.052,1.05),vec4(-.44,.83,.036,1.30),vec4(1.37,-.92,.019,1.85),
                             vec4(-2.10,-1.35,.0115,2.40),vec4(2.9,3.3,.0062,3.2),vec4(-5.2,3.6,.0036,4.3));
  for(int i=0;i<6;i++){
    vec4 k=wave[i];
    float a=dot(q,k.xy)+t*k.w+float(i)*1.7;
    // Long swells push the short ones around, so no line runs straight.
    a+=1.1*sin(dot(q,k.yx*vec2(.31,-.27))+t*.21*k.w);
    float amp=k.z*(i<2?1.:fine);
    w+=vec3(amp*sin(a),amp*cos(a)*k.xy);
  }
  return w;
}
vec2 captureUv(vec3 p,float scale,float lift){
  vec4 clip=pc.vp*vec4(vec3(p.x,p.y+lift,p.z)/scale,1.);
  return vec2(.5)+vec2(.5,-.5)*clip.xy/max(clip.w,1e-6);
}
// Smooth noise on a lattice, 0..1.
float ribbon(vec2 q){
  vec2 i=floor(q),f=q-i; f=f*f*(3.-2.*f);
  float a=blockNoise(vec3(mod(i,512.),3.)),b=blockNoise(vec3(mod(i+vec2(1.,0.),512.),3.));
  float c=blockNoise(vec3(mod(i+vec2(0.,1.),512.),3.)),d=blockNoise(vec3(mod(i+1.,512.),3.));
  return .5+mix(mix(a,b,f.x),mix(c,d,f.x),f.y);
}
// Threads of falling water: smooth noise through space, drawn out along the
// drop. It has no seam where a sheet turns a corner of the rim.
float thread(vec2 at,float across,float down){
  vec3 q=vec3(at*across,down),i=floor(q),f=q-i; f=f*f*(3.-2.*f); i=mod(i,512.);
  vec2 e=vec2(1.,0.);
  vec4 a=vec4(blockNoise(i),blockNoise(i+e.xyy),blockNoise(i+e.yxy),blockNoise(i+e.xxy));
  vec4 b=vec4(blockNoise(i+e.yyx),blockNoise(i+e.xyx),blockNoise(i+e.yxx),blockNoise(i+e.xxx));
  a=mix(a,b,f.z); a.xy=mix(a.xz,a.yw,f.x);
  return .5+1.25*mix(a.x,a.y,f.y);
}
// Falling water as a sculpted ribbon: smooth folds that hang down the sheet in
// a few light blues, parting into clean columns on the way, and rings of foam
// where it lands. Only slow glints move, so it stays calm at every distance.
vec3 fallFace(vec3 p,vec3 ray,vec3 n,vec3 lit,vec3 direct,vec3 sun,float t,float dist,float footprint,vec3 mark,int behind,vec4 haze){
  // mark: nearness of the foot, of a free side, and of the lip.
  float foot=mark.x,side=mark.y;
  float w0=1.-smoothstep(.5,2.2,footprint),w1=1.-smoothstep(.16,.8,footprint);
  float sway=.10*sin(p.y*.13+t*.9);
  vec2 along=normalize(vec2(n.z,-n.x)+vec2(1e-4)),at=p.xz+along*sway;
  // The folds, and how they turn to the light.
  float slow=t*.10,e=.16+footprint;
  float wide=thread(at,.52,slow),wide_=thread(at+along*e,.52,slow);
  float thin=thread(at,1.7,slow+9.+p.y*.012),thin_=thread(at+along*e*.5,1.7,slow+9.+p.y*.012);
  float turn=w0*(wide_-wide)/e*.95+w1*(thin_-thin)/e*.42;
  vec3 m=normalize(n+vec3(along.x,0.,along.y)*clamp(turn,-1.2,1.2));
  float sunny=.5+.5*dot(m,normalize(sun+vec3(0.,.35,0.)));
  // Long glints slide down the folds.
  float glint=smoothstep(.60,.86,thread(at,1.05,(p.y+t*7.5)*.075+1.6*wide))*w0;
  float tone=.16+.46*sunny+.34*mix(.5,wide,w0)+.14*(mix(.5,thin,w1)-.5)+.16*glint;
  vec3 color=mix(vec3(.105,.375,.560),vec3(.270,.640,.800),smoothstep(.20,.56,tone));
  color=mix(color,vec3(.680,.900,.965),smoothstep(.54,.92,tone));
  float facing=abs(dot(ray,m)),rim=pow(1.-facing,3.);
  color+=vec3(.10,.15,.16)*rim;
  lit/=1.+.35*max(0.,dot(lit,vec3(.2126,.7152,.0722))-.75);
  color=color*lit+direct*vec3(.05,.13,.14)*pow(max(dot(ray,sun),0.),5.);
  // Clear in the hollows, whiter on the folds, along the edges and where air
  // gets in near the foot.
  float hem=1.-smoothstep(.0,.22,min(side,1.-side));
  float air=max(smoothstep(.50,.86,tone),max(.70*hem,.75*foot));
  color=mix(color,vec3(.80,.95,.99)*lit,.42*hem+.50*foot);
  float cover=mix(.40,.84,air)+.25*rim*(1.-hem),hold=1.-smoothstep(.0,.06,.03-min(side,1.-side));
  if(vUV2.x>.5){
    // The pool: rings run outwards and break up towards its edge.
    float r=vUV2.x-1.,angle=thread(p.xz,.55,t*.25);
    float line=r*3.6-t*.62+.75*(angle-.5),f=abs(fract(line)-.5)*2.,soft=clamp(footprint*.9,.12,.5);
    float ring=smoothstep(.60-soft,.60+soft,f)*(1.-.55*r)*smoothstep(-.1,.35,1.-r+.5*(angle-.5));
    float core=1.-smoothstep(.12,.42,r+.16*(angle-.5));
    float white=max(ring,core);
    color=mix(vec3(.235,.640,.760),vec3(.90,.975,1.),white)*lit;
    cover=mix(.38,.90,white); turn=.6*(ring-.4);
    hold=1.-smoothstep(.80,.96,r+.22*(angle-.5));
  }
  color=mix(color,haze.rgb,haze.a);
  if(hold<.02 || ((behind<0 || behind>=1024) && hold<.5)) discard;
  if(behind<0 || behind>=1024) return displayEncode(color,gl_FragCoord.xy);
  vec2 uv=gl_FragCoord.xy/vec2(textureSize(texSamplers[nonuniformEXT(uint(behind))],0));
  vec2 bent=uv+vec2(turn*.020*hold/(1.+.12*dist),0.);
  vec3 back=srgbToLinear(textureLod(texSamplers[nonuniformEXT(uint(behind))],clamp(bent,0.,1.),0.).rgb);
  return ditherSrgb8(linearToSrgb(mix(back,displayTransform(color),cover*hold)),gl_FragCoord.xy);
}
// A stream on the land: the clear pale blue of the falls it feeds, with a few
// long soft ripples wandering over it.
vec3 streamFace(vec3 p,vec3 ray,float across,vec3 lit,vec3 sun,float cover,float t,float dist,float footprint,int behind,vec4 haze){
  float w0=1.-smoothstep(.5,2.2,footprint);
  float a=thread(p.xz,.30,t*.16),b=thread(p.zx+a*1.4,.62,t*.24+5.);
  // Streaks run with the banks, the banks are smooth, with a pale rim.
  float bank=abs(across)+.16*(thread(p.xz,1.3,2.)-.5),wide_=clamp(fwidth(across)*1.2,.03,.4);
  if(bank>1.) discard;
  float field=across*2.3+1.5*a+.7*b+t*.05,f=abs(fract(field)-.5)*2.,soft=clamp(footprint*.8,.07,.5);
  float line=smoothstep(.84-soft,.84+soft,f)*smoothstep(.30,.62,b)*w0;
  line=max(line,.85*smoothstep(.86-wide_,.93,bank));
  vec3 n=normalize(vec3((a-.5)*.22,1.,(b-.5)*.22));
  vec3 mirrored=reflect(ray,n); mirrored.y=max(mirrored.y,.03);
  float fresnel=.03+.55*pow(1.-clamp(-dot(n,ray),0.,1.),5.);
  vec3 color=mix(vec3(.105,.430,.590),vec3(.270,.660,.800),smoothstep(.25,.75,.6*a+.4*b))*lit;
  vec3 sky=skyRadiance(normalize(mirrored),sun,cover); sky/=1.+.55*max(dot(sky,vec3(.2126,.7152,.0722))-.45,0.);
  color=mix(mix(color,sky,fresnel),vec3(.86,.96,.99)*lit,line*.72);
  float body=mix(.62,.92,max(line,fresnel));
  color=mix(color,haze.rgb,haze.a);
  if(behind<0 || behind>=1024) return displayEncode(color,gl_FragCoord.xy);
  vec2 uv=gl_FragCoord.xy/vec2(textureSize(texSamplers[nonuniformEXT(uint(behind))],0))+n.xz*.08/(1.+.12*dist);
  vec3 back=srgbToLinear(textureLod(texSamplers[nonuniformEXT(uint(behind))],clamp(uv,0.,1.),0.).rgb);
  return ditherSrgb8(linearToSrgb(mix(back*vec3(.72,.90,.95),displayTransform(color),max(body,haze.a))),gl_FragCoord.xy);
}
// Lines of foam between rounded cells that drift and breathe. x: the line,
// y: how far into a cell. `wide` is the line's half width in cells.
vec2 foamCells(vec2 p,float t,float wide,float soft){
  vec2 c=floor(p),f=p-c; float a=8.,b=8.;
  for(int j=-1;j<=1;j++) for(int i=-1;i<=1;i++){
    vec2 o=vec2(i,j),h=fract(sin(vec2(dot(c+o,vec2(127.1,311.7)),dot(c+o,vec2(269.5,183.3))))*43758.5453);
    float d=length(o+.5+.36*sin(t*(.55+.5*h.x)+6.2831853*h)-f);
    // A soft minimum rounds the corners where three cells meet.
    if(d<a){ b=a; a=d; } else b=min(b,d);
  }
  float gap=b-a;
  return vec2(1.-smoothstep(wide,wide+soft,gap),gap);
}
#ifdef NY_BLOCK_WORLD
// Heights streamed by voxel/terrain.ny (_skyline): r the ground, g and b the
// bottom and top of what hangs over it, a which copy of the wrapped window
// the column belongs to. Three levels stand above each other, 0.5 to 2 m.
int sunMap(){ return int((pc.bsdf0Packed>>17)&4095u)-1; }
bool sunColumn(int id,int wide,vec2 at,inout int level,out vec4 column){
  for(;level<3;level++){
    ivec2 c=ivec2(floor(at*2./float(1<<level)));
    ivec2 turn=ivec2(floor(vec2(c)/float(wide))),q=c-turn*wide;
    column=texelFetch(texSamplers[nonuniformEXT(uint(id))],ivec2(q.x,q.y+level*wide),0);
    if(int(column.a+.5)==((turn.x&15)|((turn.y&15)<<4))) return true;
  }
  return false;
}
// Smooth land runs evenly between the middles of its columns: the hundredths
// of the window number say so.
bool sunSmooth(vec4 column){ return fract((column.a-floor(column.a+.5))*10.+.05)>.25; }
float sunGround(int id,int wide,vec2 at,int level,float r){
  vec2 u=at*2./float(1<<level)-.5,f=fract(u); ivec2 c=ivec2(floor(u)); vec4 h;
  for(int k=0;k<4;k++){
    ivec2 e=c+ivec2(k&1,k>>1),q=e-ivec2(floor(vec2(e)/float(wide)))*wide;
    h[k]=texelFetch(texSamplers[nonuniformEXT(uint(id))],ivec2(q.x,q.y+level*wide),0).r;
  }
  h=mix(vec4(r),h,lessThan(abs(h-r),vec4(24.)));
  return mix(mix(h.x,h.y,f.x),mix(h.z,h.w,f.x),f.y);
}
// Walk from a face toward the light through those columns, 0 dark to 1 lit.
// The edge is as sharp as a block at its foot and softens with the way.
float sunWalk(vec3 p,vec3 n,vec3 key,float dist,float grain,float skip){
  int id=sunMap();
  if(id<0 || key.y<=.01) return 1.;
  int level=dist>240. ? 2 : (dist>110. ? 1 : 0);
  int wide=textureSize(texSamplers[nonuniformEXT(uint(id))],0).x;
  float cell=.5*float(1<<level),dark=0.;
  vec3 slope=key/max(length(key.xz),.05);
  vec3 from=p+n*(.06+.0012*dist); from.y+=8.;
  float s=skip+cell*(.22+.55*grain),step_=cell*.80;
  // Preserve the short contact steps. Widen the search faster once
  // a step covers several texels, especially on distant slopes.
  float distant=smoothstep(32.,260.,dist);
  float growth=mix(1.165,1.31,distant);
  for(int i=0;i<26;i++){
    // Time to rise past the tallest thing about: open sky from here on.
    vec3 q=from+slope*s;
    if(q.y>460.) break;
    vec4 c;
    if(!sunColumn(id,wide,q.xz,level,c)) break;
    if(sunSmooth(c) && abs(c.r-q.y)<4.*cell) c.r=sunGround(id,wide,q.xz,level,c.r)-.10-.12*cell;
    float soft=.03+.016*s,over=max(c.r-q.y,min(q.y-c.g,c.b-q.y));
    dark=max(dark,smoothstep(-soft,soft,over));
    if(dark>.97) return 0.;
    s+=step_;
    step_*=i<6 ? 1.075 : growth;
    if(s>mix(95.,155.,distant)) break;
    if(step_>1.8*cell && level<2){ level++; cell*=2.; }
  }
  return 1.-dark;
}
// Follow a mirrored ray through the same columns until it meets land or a
// crown. The point is then looked up in the finished picture, so banks,
// trees and falls stand in the water. w: how sure the hit is.
vec4 mirrorWalk(vec3 p,vec3 dir,float dist,float grain){
  int id=sunMap();
  float flat_=length(dir.xz);
  if(id<0 || flat_<.05) return vec4(0.);
  int wide=textureSize(texSamplers[nonuniformEXT(uint(id))],0).x;
  int level=dist>200. ? 2 : (dist>70. ? 1 : 0);
  vec3 from=p; from.y+=8.;
  float step_=.45*float(1<<level),s=step_*(.4+.6*grain),last=0.;
  for(int i=0;i<40;i++){
    vec3 q=from+dir*(s/flat_);
    if(q.y>420.) break;
    vec4 c;
    if(!sunColumn(id,wide,q.xz,level,c)) break;
    if(q.y<c.r || (q.y>c.g && q.y<c.b)){
      // Halve the last stride to land on the face itself.
      float a=last,b=s;
      for(int k=0;k<4;k++){
        float m=.5*(a+b); vec3 h=from+dir*(m/flat_); vec4 d; int l=level;
        if(sunColumn(id,wide,h.xz,l,d) && (h.y<d.r || (h.y>d.g && h.y<d.b))) b=m; else a=m;
      }
      vec3 h=p+dir*(b/flat_);
      return vec4(h,1.-smoothstep(260.,420.,s));
    }
    last=s; s+=step_; step_*=1.115;
    if(step_>1.6*float(1<<level) && level<2) level++;
  }
  return vec4(0.);
}
#endif
vec3 waterFace(int kind,int detail,int level,vec3 p,vec3 ray,vec3 face,vec3 tint,vec3 lit,vec3 direct,vec3 sun,vec3 key,
               vec4 air,vec4 at,float eyeY,int behind,float roof,float at_cover){
  // roof: 1 under the open sky, 0 deep in a cave, where no sky is mirrored.
  float day=air.x*mix(.12,1.,roof),storm=air.y,cover=air.z,t=air.w,dist=at.x,footprint=at.y;
  bool clearView=behind>=0 && behind<1024;
  float fine=1.-smoothstep(.10,.75,footprint),broad=1.-smoothstep(1.,6.,footprint);
  vec3 wave=swell(p.xz,t,fine)*broad;
#ifdef NY_BLOCK_WORLD
  // Transport four FFT bands in world metres. Heights and gradients come
  // from the same field. Discard unresolved bands before texture sampling.
  uint slot=(pc.bsdf3Packed>>2u)&2047u;
  if(slot>0u && slot<=1024u && roof>.1){
    const vec4 span=vec4(600.,96.,16.,2.);
    const vec4 height=vec4(.55,.21,.046,.006);
    const vec4 cycles=vec4(11.,39.,113.,293.);
    vec3 ocean=vec3(0.);
    for(int i=0;i<4;i++){
      float fade=1.-smoothstep(.017,.07,footprint/span[i]);
      if(fade<=0.) break;
      // Integer tile offsets after one full wind-clock period.
      vec2 uv=p.xz/span[i]-vec2(cycles[i],round(cycles[i]*(.23+.12*float(i))))*(t/1024.);
      float h=textureLod(texSamplers[nonuniformEXT(slot-1u)],uv,0.)[i];
      float u=textureLodOffset(texSamplers[nonuniformEXT(slot-1u)],uv,0.,ivec2(1,0))[i];
      float v=textureLodOffset(texSamplers[nonuniformEXT(slot-1u)],uv,0.,ivec2(0,1))[i];
      ocean+=height[i]*fade*vec3(h-.5,(vec2(u,v)-h)*(64./span[i]));
    }
    wave=wave*.66+ocean*roof*(.68+1.18*storm);
  }
#endif
  vec2 here=clearView ? gl_FragCoord.xy/vec2(textureSize(texSamplers[nonuniformEXT(uint(behind))],0)) : vec2(0.);
  if(kind==21){
    // From below: past the critical angle a mirror of the deep, straight up
    // a round window that holds the whole sky and shore, bent by the swell.
    vec3 lens=normalize(vec3(-wave.y*3.2,1.,-wave.z*3.2));
    float cosine=clamp(dot(ray,lens),0.,1.),k=1.-1.777*(1.-cosine*cosine);
    vec3 up=refract(ray,-lens,1.333);
    if(k<=0.) up=ray;
    float cost=sqrt(max(k,0.)),mirrored=1.;
    if(k>0.){
      float rs=(1.333*cosine-cost)/(1.333*cosine+cost),rp=(cosine-1.333*cost)/(cosine+1.333*cost);
      mirrored=clamp(.5*(rs*rs+rp*rp),0.,1.);
    }
    float depth=max(p.y-eyeY,0.);
    vec3 back=reflect(ray,-lens);
    vec3 deep=waterVolume(ray,sun,day,storm,depth,t);
    vec3 below=waterVolume(back,sun,day,storm,depth+1.5,t)
      +vec3(.10,.36,.32)*(.25+1.5*causticNet(p.xz*.8+wave.yz*4.,t)*fine)*day*(1.-.7*storm);
    vec3 sky=skyRadiance(normalize(vec3(up.x,max(up.y,.02),up.z)),sun,cover)
      +sunlight(sun)*(.5*pow(max(dot(up,sun),0.),60.)+6.*pow(max(dot(up,sun),0.),900.))*(1.-storm);
    vec3 clear=exp(-dist*vec3(.135,.038,.033));
    vec3 through=displayTransform(sky);
    if(clearView){
      // The shore and the sky as drawn, looked up where the bent ray goes.
      // Past the frame's edge the picture runs on as its own reflection,
      // so the shore closes the ring without a seam.
      vec2 uv=captureUv(p+up*14.,at.z,at.w),out_=max(-uv,uv-1.);
      float seen=(1.-smoothstep(.25,.85,max(out_.x,out_.y)))*step(.05,up.y)*step(0.,dot(up,normalize(ray+vec3(0.,.3,0.)))-.15);
      uv=1.-abs(1.-mod(uv,2.));
      vec3 real=srgbToLinear(textureLod(texSamplers[nonuniformEXT(uint(behind))],clamp(uv,0.,1.),0.).rgb);
      through=mix(through,real,seen);
    }
    // The ceiling itself: a net of light that swims over the round window,
    // brighter where a wave leans into the sun, and a bright rim around it.
    float net=causticNet(p.xz*.30+wave.yz*3.,t*.8)*broad;
    float hem=smoothstep(.0,.05,k)*(1.-smoothstep(.05,.34,k));
    through=through*mix(vec3(.62,.90,.93),vec3(1.),.45*(1.-mirrored))
      +displayTransform(sunlight(sun)*.5+vec3(.25,.45,.48)*day)*(.34*net*(.45+.55*day)+.20*hem*day)*(1.-.6*storm);
    vec3 shown=mix(displayTransform(mix(deep,below,clear)),mix(displayTransform(deep),through,clear),1.-mirrored);
    return ditherSrgb8(linearToSrgb(shown),gl_FragCoord.xy);
  }
  // Gusts wander over the surface: ruffled dark patches between smooth ones
  // that hold a clean mirror.
  float gust=.5+.5*sin(dot(p.xz,vec2(.021,.013))+1.9*sin(dot(p.xz,vec2(-.009,.017))+t*.11)+t*.17);
  gust=smoothstep(.25,.85,gust*.7+.3*(.5+.5*sin(dot(p.xz,vec2(.067,-.049))-t*.23+gust*2.)));
  wave.yz*=mix(.42,1.18,gust);
  float rainy=roof>.6 && blockSnow()<.5 ? rainAmount(cover) : 0.;
  if(rainy>0. && footprint<.09){
    // Rings where drops land, two generations of them.
    for(int i=0;i<2;i++){
      vec2 g=p.xz*(2.1+1.3*float(i))+float(i)*17.3,c=floor(g),f=g-c-.5;
      float h=fract(sin(dot(c,vec2(127.1,311.7))+float(i)*9.1)*43758.5453),age=fract(t*(.9+.5*h)+h*7.);
      f-=vec2(h-.5,fract(h*37.)-.5)*.45;
      float r=length(f),ring=sin((r-age*.42)*46.)*exp(-abs(r-age*.42)*22.)*(1.-age)*(1.-smoothstep(.02,.09,footprint));
      wave.yz+=rainy*ring*.34*f/max(r,.04);
    }
  }
  vec3 normal=normalize(vec3(-wave.y,1.,-wave.z));
  // The corner colours carry how deep it is here.
  float depth=9.*(1.-sqrt(clamp((tint.g*255.-74.)/140.,0.,1.)));
  vec3 dive=refract(ray,normalize(vec3(-wave.y*1.6,1.,-wave.z*1.6)),.75);
  float path=depth/max(-dive.y,.30);
  vec3 bed=p+dive*path;
  bool stream=p.y>-7.6 && kind==20;
  vec3 clear=exp(-path*vec3(.36,.085,.070));
  // A mountain stream is thin, yet it should read as water, not wet stone.
  if(stream) clear*=vec3(.22,.46,.52);
  // Sunlight that came in through the ripples: a sharp net in the shallows
  // that spreads and softens on the way down, and shafts hanging between.
  vec2 lane=key.xz/max(key.y,.35);
  float crisp=1.-smoothstep(.05,.42,footprint);
  vec2 net_=bed.xz+lane*depth;
  float focus=(.62*causticNet(net_*1.15,t)+.38*causticNet(net_.yx*2.1+4.,t*1.2))*crisp*exp(-depth*.20);
  float shaft=0.;
  if(crisp>0.) for(int i=1;i<=3;i++){
    vec3 mid=p+dive*(path*float(i)*.25);
    shaft+=causticNet((mid.xz+lane*(p.y-mid.y))*.36,t)*crisp*.33;
  }
  float toward=max(dot(ray,sun),0.);
  // Painted zones: mint at the edge, turquoise, then a deep clean blue. Their
  // borders wander with the swell, so depth reads as soft shapes.
  float roam=.5*sin(p.x*.41+1.3*sin(p.z*.29)+t*.31)+.5*sin(p.z*.37-1.1*sin(p.x*.33)-t*.27);
  float zone=depth+.35*roam*min(depth,1.);
  vec3 tone=mix(vec3(.026,.250,.290),vec3(.010,.165,.265),smoothstep(.35,1.9,zone));
  tone=mix(tone,vec3(.006,.092,.185),smoothstep(2.2,4.8,zone));
  tone=mix(tone,vec3(.004,.044,.118),smoothstep(5.2,8.8,zone));
  // The backs of the swells catch the sky as one lighter tone.
  tone*=mix(1.10,.88,gust);
  tone*=1.+.38*smoothstep(.012,.034,wave.x)*broad-.10*smoothstep(-.01,-.04,wave.x)*broad;
  vec3 body=tone*(.35+.65*day)*(1.-.45*storm)*mix(.80,1.15,clear.g)
    +direct*vec3(.010,.085,.078)*(.35+1.1*shaft)
    +direct*vec3(.02,.17,.13)*pow(toward,4.)*smoothstep(-.05,.10,wave.x);
  vec3 mirrored=reflect(ray,normal);
  mirrored.y=max(.015,mirrored.y);
  float nv=clamp(-dot(normal,ray),0.,1.),fresnel=.022+.860*pow(1.-nv,5.);
  if(stream) fresnel*=.45;
  vec3 gloss=skyRadiance(normalize(mirrored+vec3(0.,.06,0.)),sun,cover);
  // Leave the glow around the sun to the glint: the sheen stays a colour.
  gloss=mix(vec3(.004,.012,.017),gloss,roof);
  gloss/=1.+.55*max(dot(gloss,vec3(.2126,.7152,.0722))-.45,0.);
  // One clean glint, tight close by and a broad road of light far out.
  float shine=max(dot(normalize(mirrored),key),0.);
  vec3 glint=direct*(.035*pow(shine,24.)+mix(.45,4.2,fine)*pow(shine,mix(260.,1900.,fine)));
  float foam=0.;
#ifdef NY_BLOCK_WORLD
  bool hasFoam=(pc.bsdf0Packed&65536u)==0u;
#else
  bool hasFoam=true;
#endif
  if(hasFoam && detail!=0){
    // A thin wash on edges that meet land, and one ring drifting off it.
    float width=.5*exp2(float(level));
    vec2 uv=fract(p.xz/width);
    vec4 edge=vec4(uv.x,1.-uv.x,uv.y,1.-uv.y)*width;
    edge+=mix(vec4(1.),vec4(0.),greaterThan(ivec4(detail)&ivec4(1,2,4,8),ivec4(0)));
    float shore=min(min(edge.x,edge.y),min(edge.z,edge.w));
    float chop=ribbon(p.xz*2.9+vec2(.31,-.23)*t);
    float surge=.5+.5*sin(t*1.9+dot(p.xz,vec2(1.3,.9))+chop*3.1);
    float line=.015+.048*surge+.028*chop+clamp(wave.x,-.1,.1)*.14;
    float soft=max(footprint*1.2,.012);
    float ring=abs(shore-(.105+.094*surge+.047*chop));
    float bubbles=(1.-smoothstep(.008,.015+soft,ring))*smoothstep(.29,.74,chop);
    foam=max((1.-smoothstep(line,line+soft*1.6,shore))*.75,bubbles*.56)*(1.-smoothstep(.05,.40,footprint));
  }
  float lace=1.-smoothstep(.10,.80,footprint);
  if(hasFoam && lace>0. && roof>.6){
    // Cells of foam. Pushing the lookup with slow waves keeps every edge
    // rounded and alive; the lines are full near land and thin to threads.
    vec2 q=p.xz*.62+wave.yz*1.1+vec2(t*.050,-t*.032);
    q+=.20*vec2(sin(p.z*.83+t*.47),sin(p.x*.77-t*.41));
    float soft=.020+footprint*.9,near=1.-smoothstep(.25,2.6,depth);
    float patchy=smoothstep(-.35,.75,roam);
    vec2 net=foamCells(q,t,mix(.0,.020,near),soft*.8);
    // Torn by the wind: threads come and go along their length.
    float torn=smoothstep(.46,.70,ribbon(p.xz*1.35+vec2(-.11,.16)*t)*.6+ribbon(p.xz*4.7+vec2(.2,.13)*t)*.4);
    float threads=net.x*torn*mix(.05+.16*patchy*smoothstep(.010,.030,wave.x),.52,near*near);
    // Bands that roll up the beach and break over the cells.
    float beach=1.-smoothstep(.25,1.5,depth);
    if(beach>0.){
      float run=depth*2.1+t*.30+.22*roam+.16*sin(dot(p.xz,vec2(1.7,-1.3))+t*.6),k=fract(run);
      float w=footprint*2.+.05,roll=smoothstep(0.,w,k)*(1.-smoothstep(.13,.20+w,k));
      float holes=smoothstep(.02,.16,net.y);
      threads=max(threads,roll*beach*mix(.85,.30,holes)*(.35+.65*torn));
      threads=max(threads,(1.-smoothstep(.05,.13+footprint,depth+.05*roam))*.7*(.5+.5*torn));
    }
    foam=max(foam,threads*lace);
  }
  if(kind==20 && storm>.15 && depth>2.){
    // Whitecaps: short torn crests that run with the wind when it blows.
    vec2 q=p.xz*vec2(.115,.30)+vec2(-t*.16,t*.05);
    float cap=ribbon(q+1.4*wave.yz)*ribbon(q*2.7+3.1);
    foam=max(foam,smoothstep(.36,.60,cap)*gust*storm*smoothstep(2.,5.,depth)*(1.-smoothstep(1.2,7.,footprint))*.8);
  }
  // Mountain streams keep their colour: the shore foam of every step together
  // made them read as white stairs. Threads that run along are enough.
  if(p.y>-7.6 && kind==20){
    float run=ribbon(vec2(dot(p.xz,vec2(.8,.6))*2.6,dot(p.xz,vec2(-.6,.8))*.7+t*1.4));
    foam=foam*.30+.34*smoothstep(.56,.80,run)*(1.-smoothstep(.10,.60,footprint));
  }
  vec3 wash=lit*vec3(.84,.96,.97);
  vec3 eye=vec3(p.x-ray.x*dist,eyeY,p.z-ray.z*dist);
  float far=blockAir(dist,ray.y,eyeY,stormCells() ? stormAlong(eye,ray,dist,t,at_cover) : storm);
  vec3 haze=skyRadiance(normalize(vec3(ray.x,.045+max(0.,-ray.y)*1.1,ray.z)),sun,stormCells() ? skyCover(eye,ray,t,at_cover) : cover)+direct*pow(toward,9.)*.15;
  haze/=1.+.55*max(0.,dot(haze,vec3(.2126,.7152,.0722))-.55);
  haze*=mix(1.,.62,smoothstep(3000.,12000.,eyeY));
  if(!clearView){
    foam*=.22;
    float rock=blockNoise(vec3(floor(bed.xz*2.),5.))*fine;
    vec3 sand=mix(vec3(.30,.255,.165),vec3(.105,.130,.10),smoothstep(1.5,6.,depth+3.*rock))*(1.+.34*rock);
    vec3 under=sand*lit*(1.+.16*focus*day)*clear+body*(1.-clear);
    return displayEncode(mix(mix(mix(under,gloss,fresnel)+glint,wash,foam),haze,far),gl_FragCoord.xy);
  }
  // Where the bent ray lands on screen. Short of the frame's edge, or on
  // something that stands before the water, look straight through instead.
  vec2 uv=captureUv(bed,at.z,at.w),rim=min(uv,1.-uv);
  uv=mix(here,uv,smoothstep(0.,.05,min(rim.x,rim.y))*(1.-smoothstep(380.,460.,eyeY)));
  int id=int(scene.targets.y)-1;
  bool deepView=id>=0 && id<1024;
  ivec2 size=deepView ? textureSize(texSamplers[nonuniformEXT(uint(id))],0) : ivec2(1);
  if(deepView){
    // How far under the surface each picture point really is. A body close
    // below it is bent less, tinted less and stays sharp, and one that stands
    // before the water leaves no print in it.
    vec2 bent=uv;
    float sunk=(viewDistance(id,bent,size)*gl_FragCoord.w-1.)*dist;
    if(sunk<path){
      uv=mix(here,bent,clamp(sunk/path,0.,1.));
      sunk=(viewDistance(id,uv,size)*gl_FragCoord.w-1.)*dist;
      if(sunk<-.01){ uv=here; sunk=(viewDistance(id,uv,size)*gl_FragCoord.w-1.)*dist; }
    }
    if(sunk<path && dist<60.){
      path=mix(max(sunk,0.),path,smoothstep(40.,60.,dist));
      clear=exp(-path*vec3(.36,.085,.070));
      if(stream) clear*=vec3(.22,.46,.52);
    }
  }
  vec3 real=srgbToLinear(textureLod(texSamplers[nonuniformEXT(uint(behind))],uv,0.).rgb);
  // Water scatters: what lies deeper is seen ever softer, so the steps of
  // the bed melt into one slope instead of drawing dark contour lines.
  float melt=smoothstep(.10,1.7,path)*.026/(1.+dist*.030);
  if(melt>.0006){
    vec2 wide=vec2(melt*vec2(textureSize(texSamplers[nonuniformEXT(uint(behind))],0)).y/vec2(textureSize(texSamplers[nonuniformEXT(uint(behind))],0)).x,melt);
    float turn=6.2831853*fract(52.9829189*fract(dot(gl_FragCoord.xy,vec2(.06711056,.00583715))));
    float sum=1.;
    for(int i=0;i<6;i++){
      float a=turn+float(i)*2.39996,rad=sqrt((float(i)+.7)/6.);
      vec2 q=clamp(uv+vec2(cos(a),sin(a))*rad*wide,0.,1.);
      // Only what lies as deep may bleed in: neither a swimmer's head above
      // the water nor the limbs just below it.
      if(deepView && (viewDistance(id,q,size)*gl_FragCoord.w-1.)*dist<path*.6) continue;
      real+=srgbToLinear(textureLod(texSamplers[nonuniformEXT(uint(behind))],q,0.).rgb); sum+=1.;
    }
    real/=sum;
  }
  real*=.94+.80*focus*day*(1.-storm);
  float stood=0.; vec3 image=vec3(0.);
#ifdef NY_BLOCK_WORLD
  if(fresnel>.03 && globe(eyeY)<=0.){
    float grain=fract(52.9829189*fract(dot(gl_FragCoord.xy+5.588238*float((pc.alphaPacked>>8)&63u),vec2(.06711056,.00583715))));
    vec4 hit=mirrorWalk(p,normalize(mirrored),dist,grain);
    if(hit.w>0.){
      vec2 at_=captureUv(hit.xyz,at.z,at.w),edge=min(at_,1.-at_);
      float seen=smoothstep(0.,.10,min(edge.x,edge.y))*step(0.,dot(hit.xyz-p,ray)+dist);
      image=srgbToLinear(textureLod(texSamplers[nonuniformEXT(uint(behind))],clamp(at_,0.,1.),0.).rgb);
      // Out of the frame: a bank in shade, in the colours of the haze.
      vec3 bank=displayTransform(mix(vec3(.035,.070,.030)*(.3+day),gloss,.25));
      image=mix(bank,image,seen); stood=hit.w;
    }
  }
#endif
  // The picture is already toned for display: tone only what is added.
  float keep=(1.-fresnel)*(1.-foam)*(1.-far);
  vec3 added=mix(mix(body*(1.-clear)*(1.-fresnel)+gloss*fresnel*(1.-stood)+glint*(1.-.9*stood),wash,foam),haze,far);
  vec3 mirror_=image*stood*fresnel*(1.-foam)*(1.-far);
  return ditherSrgb8(linearToSrgb(real*clear*keep+mirror_+displayTransform(added)),gl_FragCoord.xy);
}
vec3 stratum(int row){
  // Which of four stones a layer is made of; terrain.ny picks the same way.
  uint h=uint(row)*0x27d4eb2du+7u*0x165667b1u+81u*0x9e3779b9u;
  h^=h>>15; h*=0x5ebca6bu; h^=h>>13; h*=0x42b2ae35u; h^=h>>16;
  const vec3 stone[4]=vec3[4](vec3(.624,.188,.069),vec3(.730,.362,.156),vec3(.423,.114,.050),vec3(.791,.552,.332));
  return stone[h%4u];
}
// The haze between the eye and a point: its colour, and how much it hides.
vec4 aerial(vec3 p,vec3 offset,vec3 ray,float dist,float eyeY,float cover,float storm,float secs,float calm,float open,vec3 direct,vec3 sun,float toward){
  // blockAir has no local extinction in the first 23 metres.
  if(dist<=23.) return vec4(0.);
  float beyond=cover,wetAir=storm;
  if(stormCells()){
    vec3 eye=vec3(p.x-offset.x,eyeY,p.z-offset.z);
    wetAir=stormAlong(eye,ray,dist,secs,calm); beyond=skyCover(eye,ray,secs,calm);
  }
  float air=blockAir(dist,ray.y,eyeY,wetAir)*mix(.25,1.,max(open,smoothstep(60.,260.,dist)));
  if(air<=0.) return vec4(0.);
  // Below the horizon the glow fades with the true angle from the sun, so it
  // stays round instead of running down the land as a bright column.
  vec3 horizon=skyRadiance(normalize(vec3(ray.x,.045+max(0.,-ray.y)*1.1,ray.z)),sun,beyond)
              +direct*(.15*pow(toward,9.)+.05*pow(toward,2.))*(1.-.8*wetAir);
  // Haze never outshines what stands in it: bright air keeps its colour.
  horizon/=1.+.55*max(0.,dot(horizon,vec3(.2126,.7152,.0722))-.55);
  return vec4(horizon*(1.-.45*rainAmount(beyond))*mix(1.,.62,smoothstep(3000.,12000.,eyeY)),air);
}
// Distant slopes are drawn as the stairs of blocks they stand for: on each
// course of height b, the part of it the eye would see as riser turns to a
// wall along x or z, the rest lies flat. Adds a shade per block in w.
vec4 stairs(vec3 p,vec3 n,vec3 ray,float b,float soft){
  float flat_=length(n.xz);
  if(flat_<.02) return vec4(0.,1.,0.,blockNoise(floor(p/b+.001)));
  vec2 downhill=n.xz/flat_;
  vec3 at_=floor(p/b+vec3(.001));
  // Corners of blocks: a cell shows the wall its slope leans to more often.
  float ax=n.x*n.x/(flat_*flat_),pick=.5+.5*blockNoise(vec3(floor((p.x+p.z)/b),at_.y,floor((p.x-p.z)/b)));
  bool alongX=pick<ax;
  vec3 wall=alongX ? vec3(sign(n.x),0.,0.) : vec3(0.,0.,sign(n.z));
  float riser=max(-dot(ray.xz,downhill),0.)*flat_/max(n.y,.05),tread=max(-ray.y,0.);
  float part=riser/max(riser+tread,.001),course=fract(p.y/b);
  float up=smoothstep(part-soft,part+soft,course)*step(.001,tread+.001);
  return vec4(mix(wall,vec3(0.,1.,0.),up),blockNoise(at_)*.8);
}
// Leaves of a crown as seen on one face: overlapping leaflets, each with its
// own place, turn and shade. x: how near the closest leaf's rim is (below 1
// is leaf), y: its shade, z: its midrib, w: which of the layers it lies in.
vec4 leaflets(vec2 q,float salt){
  vec4 best=vec4(9.,0.,0.,0.);
  for(int layer=0;layer<2;layer++){
    vec2 g=q*(layer==0?4.:5.3)+float(layer)*vec2(3.7,1.9),c=floor(g),f=g-c;
    for(int j=-1;j<=1;j++) for(int i=-1;i<=1;i++){
      vec2 o=vec2(i,j);
      vec3 h=vec3(blockNoise(vec3(c+o,salt+float(layer)*7.)),blockNoise(vec3(c+o,salt+31.+float(layer))),blockNoise(vec3(c+o,salt+57.)));
      vec2 d=f-o-.5-h.xy*.7; float a=h.z*6.2831853;
      d=vec2(cos(a)*d.x+sin(a)*d.y,cos(a)*d.y-sin(a)*d.x);
      // Pointed at both ends, wide in the middle.
      float along=d.x/.66,rim=abs(d.y)/(.40*max(1.-along*along,.0001));
      float k=abs(along)<1. ? rim : 9.;
      if(k<1. && (best.x>=1. || h.x+float(1-layer)>best.y+best.w)) best=vec4(k,h.x,d.y/.40,float(1-layer));
      else if(best.x>=1. && k<best.x) best=vec4(k,h.x,d.y/.40,float(1-layer));
    }
  }
  return best;
}
// The face of a block: patches of tone on a grid of 16 pixels to a side, cut
// from one field through space, so they run on over seams, corners and merged
// faces. `grid` stretches the patches: beds of rock lie, fibres of wood stand.
// x: the tone, y: the light on the upper edge of a patch.
float blockTone(vec3 c,vec3 grid){
  float t=.72*fxNoise(c*grid)+.28*fxNoise(c*grid*2.7+5.);
  return floor(clamp((t-.28)*2.27,0.,.999)*4.)/3.;
}
vec2 blockFace(vec3 p,vec3 grid,vec3 up){
  vec3 c=(floor(p*32.)+.5)/32.;
  float a=blockTone(c,grid),b=blockTone(c+up/32.,grid);
  return vec2(a-.5,a-b);
}
#ifdef NY_BLOCK_TREE
// The island's painted crowns and bark (meadow.glsl) on the streamed land.
float hash(vec2 p){ vec3 q=fract(p.xyx*.1031); q+=dot(q,q.yzx+33.33); return fract((q.x+q.y)*q.z); }
vec2 hash2(vec2 p){ vec3 q=fract(p.xyx*vec3(.1031,.1030,.0973)); q+=dot(q,q.yzx+33.33); return fract((q.xx+q.yz)*q.zy); }
void autumnStops(int hue,out vec3 s,out vec3 m,out vec3 u){
   if(hue==1){ s=vec3(.068,.046,.024); m=vec3(.320,.175,.018); u=vec3(.660,.410,.045); }
   else if(hue==2){ s=vec3(.075,.032,.020); m=vec3(.380,.110,.014); u=vec3(.740,.300,.034); }
   else { s=vec3(.058,.016,.020); m=vec3(.270,.034,.022); u=vec3(.560,.095,.040); }
}
vec3 crownPaint(float r,vec3 shadeC,vec3 midC,vec3 sunC){
   r=clamp(r,0.,1.);
   return r<.5 ? mix(shadeC,midC,smoothstep(0.,.5,r)) : mix(midC,sunC,smoothstep(.5,1.,r));
}
float barkField(float angle,float height,float columns,float rate){
   vec2 p=vec2(angle*(columns/6.2831853),height*rate),i=floor(p),f=fract(p);
   vec2 a=vec2(mod(i.x,columns),i.y),b=vec2(mod(i.x+1.,columns),i.y);
   f=f*f*(3.-2.*f);
   float field=mix(mix(hash(a),hash(b),f.x),mix(hash(a+vec2(0,1)),hash(b+vec2(0,1)),f.x),f.y);
   float footprint=max(length(dFdx(p)),length(dFdy(p)));
   return mix(.5,field,1.-smoothstep(.35,1.10,footprint));
}
vec3 leafPaint(vec4 vTint,vec2 vCard,float snowy,float up){
   vec3 base; float open=vTint.z,autumnK=0.;
   if(vTint.w>8.){
      // Fir foliage follows individual boughs as tapered needle sprays.
      // The same branching outline serves the lower crown and upper leader.
      vec2 c=vCard; float hit=-1.,tone=0.,tipU=0.;
      {
         // Persistent branch structure: one tapered twig and seven short,
         // staggered lateral sprigs. Filtering only fills needles inside
         // these narrow outlines; it can never reveal the rectangular card.
         if(c.y<0. || c.y>1. || abs(c.x)>1.) discard;
         float spine=.026*(1.-.55*c.y)*(1.-smoothstep(.84,1.,c.y));
         if(abs(c.x)<spine){ hit=.45; tone=fract(vTint.y*5.7); }
         for(int twig=0;twig<7;twig++){
            float h=fract(vTint.y*13.7+float(twig)*.618034);
            float g=fract(vTint.y*7.9+float(twig)*.414214);
            float side=(twig%2==0 ? 1. : -1.)*(vTint.y<.5 ? 1. : -1.);
            float at=.09+.115*float(twig)+.024*(h-.5);
            vec2 s=vec2(0,at);
            vec2 e=vec2(side*.82*(1.-.68*at)*(.83+.17*g),at+(.13+.04*h)*(1.-.3*at));
            vec2 d=e-s,q=c-s;
            float u=dot(q,d)/dot(d,d);
            float across=dot(q,vec2(-d.y,d.x))/length(d);
            float phase=u*(7.+2.*h)+abs(across)*24.+g*3.;
            float distant=smoothstep(.20,.75,fwidth(phase));
            if(u<=0. || u>=1.) continue;
            float radius=(.055+.020*g)*(1.-.18*at)*sqrt(max(0.,sin(u*3.14159265)));
            // Four offset needle tufts keep a serrated brush outline even
            // when individual needle gaps are smaller than a pixel.
            // Fine, fern-like sprigs (the user's pick, 2026-12-24).
            radius*=.28+.72*smoothstep(.10,.75,abs(sin(u*12.56637+g*1.3+(across<0. ? .9 : 0.))));
            if(abs(across)>=radius) continue;
            if(abs(across)>.012 && abs(fract(phase)-.5)>mix(.34,.5,distant)) continue;

            float needle=1.-abs(across)/max(radius,.00001);
            if(needle>hit){ hit=needle; tone=fract(h*5.7); tipU=u; }
         }
      }
      if(hit<0.) discard;
      // Painted like the broadleaf crowns: each spray darkens toward the
      // bough and brightens to yellow-green tips; upward-facing sprays and
      // the upper crown sit higher on the ramp.
      float seed=fract(vTint.x);
      float r=.10+.55*smoothstep(.45,.95,open)+.28*c.y+.10*(tone-.5)+.06*(seed-.5);
      base=vTint.x>=1. ? crownPaint(r,vec3(.020,.060,.050),vec3(.055,.160,.045),vec3(.230,.400,.065))
         : crownPaint(r,vec3(.016,.046,.058),vec3(.036,.112,.060),vec3(.165,.300,.080));
      base*=1.+(seed-.5)*vec3(.08,-.02,-.10);
      // A darker needle base and fresh light-green growth at sprig tips.
      base*=.80+.20*hit;
      base=mix(base,vec3(.150,.300,.085),.45*smoothstep(.70,1.,tipU)*hit);
   } else {
      // A painted leaf clump, after stylised tree cards: many small pointed
      // leaves on a 10x10 grid, each turned outward from the clump centre
      // with a little jitter, the topmost (highest hash) winning. Leaves
      // near the rim poke past it, so the outline is a ragged run of tips.
      // Colour comes from the crown gradient (fract(w)), interpolated
      // across the card; a leaf only adds a soft dark rim and a faint rib.
      vec2 c=vCard; float hit=-1.,edge=0.,rib=0.,tone=0.,best=-1.,side=.5;
      int fall=int(vTint.x*.25);
      float sx=vTint.x-4.*float(fall);
      bool birchLeaf=sx>=1. && sx<2.,umbrellaLeaf=sx>=2.;
      float rr=dot(c,c);
      if(rr>1.30) discard;
      float rnd=vTint.y*37.3;
      // 14 x 14: small, distinct leaves (was 10 x 10).
      const float GRID=14.;
      vec2 g=(c*.5+.5)*GRID,gi=floor(g);
      for(int dy=-1;dy<=1;dy++) for(int dx=-1;dx<=1;dx++){
         vec2 id=gi+vec2(dx,dy);
         float hl=hash(id*1.31+rnd);
         vec2 ctr=id+.5+(hash2(id*1.7+rnd)-.5)*.5;
         vec2 fromC=(ctr/GRID)*2.-1.;
         float fr=length(fromC);
         // The clump is round-ish: no leaf roots outside its lobed rim.
         float rim=.80+.12*sin(atan(fromC.y,fromC.x)*3.+rnd)+.06*sin(atan(fromC.y,fromC.x)*5.+rnd*1.7);
         // About a quarter of the cells stay empty: open, airy sprays.
         if(fr>rim || hl<.24 || hl<best) continue;
         float a=atan(fromC.y,fromC.x)+(hl-.5)*1.3;
         if(fr<.12) a=hl*6.2831853;
         vec2 dir=vec2(cos(a),sin(a));
         float L=(birchLeaf ? 1.25 : umbrellaLeaf ? 1.55 : 1.40)*(.80+.45*fract(hl*13.1))*(.75+.35*fr);
         vec2 q=g-ctr+dir*L*.18;
         float u=dot(q,dir)/L,v=dot(q,vec2(-dir.y,dir.x));
         if(u<0. || u>1.) continue;
         // A pointed blade: widest a third of the way up, drawn out to a
         // sharp tip, and bent a little to one side along its length.
         float bendV=v-(hl-.5)*.35*L*u*u;
         // Ovate: a rounded base, widest a third up, a clean pointed tip.
         float w=L*(birchLeaf ? .26 : umbrellaLeaf ? .18 : .28)*pow(max(sin(3.1416*pow(u,.62)),0.),1.10)*(1.-.25*u);
         float d=abs(bendV)/max(w,1e-4);
         if(d<1.){
            hit=1.-d; tone=fract(hl*7.3); best=hl;
            float px=min(fwidth(d),9.);
            edge=smoothstep(.70,1.,d)*(1.-smoothstep(.20,.55,px));
            rib=(1.-smoothstep(.04,.10,d))*smoothstep(.05,.80,u)*(1.-smoothstep(.15,.50,px));
            // Painted fold: one half of the blade catches more light.
            side=bendV>0. ? 1. : 0.;
         }
      }
      // The clump's body is one painted mass; leaves only shape its rim.
      if(hit<0.){
         float th=atan(c.y,c.x);
         float body=.34+.08*sin(th*3.+rnd)+.05*sin(th*5.+rnd*1.7);
         if(sqrt(rr)>body) discard;
         hit=.55; edge=0.; rib=0.; tone=.5;
      }
      float ramp=max(vTint.w-2.,0.)/.97,seed=fract(vTint.x);
      // Three painted stops: blue-teal shade, saturated mid green, sunlit
      // yellow-green. Seeds shift a crown a little warmer or cooler.
      vec3 shadeC=vec3(.026,.072,.092),midC=vec3(.058,.185,.060),sunC=vec3(.300,.480,.065);
      if(birchLeaf){ midC=vec3(.090,.215,.045); sunC=vec3(.360,.500,.070); }
      if(umbrellaLeaf){ shadeC=vec3(.024,.060,.080); midC=vec3(.045,.150,.060); sunC=vec3(.200,.360,.080); }
      float r=clamp(ramp+.06*(tone-.5)+.08*(seed-.5),0.,1.);
      base=crownPaint(r,shadeC,midC,sunC);
      base*=1.+(seed-.5)*vec3(.10,-.02,-.12);
      if(fall>=8){
         // A dried shrub: tan and straw, darker in its core.
         base=crownPaint(r,vec3(.055,.042,.026),vec3(.180,.125,.060),vec3(.400,.300,.140))*(1.+(tone-.5)*vec3(.10,.06,0.));
         autumnK=.6;
      } else if((fall&3)!=0){
         // Autumn: the crown's own ramp in its turned hue. Half-turned trees
         // keep green in the shaded core and colour the sunlit tips; single
         // leaves stray a step warmer or cooler.
         vec3 aS,aM,aU; autumnStops(fall&3,aS,aM,aU);
         vec3 turned=crownPaint(r,aS,aM,aU)*(1.+(tone-.5)*vec3(.16,-.10,-.20));
         autumnK=fall>=4 ? smoothstep(.40,.78,r+.30*(tone-.5)) : .94+.06*tone;
         base=mix(base,turned,autumnK);
      }
      // A darker rim separates overlapping leaves, as the painted masks do.
      base*=(1.-.22*edge)*(1.-.16*rib)*(.92+.14*side)*(.95+.05*hit);
   }
   base*=.62+.38*open;
   return mix(base,vec3(.80,.86,.94),snowy*smoothstep(.05,.55,up)*(.55+.45*fract(vTint.y*9.1)));
}
#define RING(f,g) barkField(A,Y,f,g)
vec3 barkPaint(vec4 vTint,vec2 vCard){
   float A=vCard.x,Y=vCard.y; vec3 base; bool limb=vTint.x>.01;
   if(vTint.x>.5){
         float paper=RING(11.,1.4),grain=RING(34.,7.);
         // Quiet ivory paper, interrupted by separate dark lenticels. Broad
         // bright/grey peel clouds looked like chalk painted behind the marks.
         base=mix(vec3(.36,.35,.305),vec3(.43,.42,.365),paper);
         float dash=smoothstep(.64,.79,RING(7.,15.))*smoothstep(.30,.65,RING(18.,1.1));
         base=mix(base,vec3(.045,.043,.036),dash*.92);
         base*=1.+.025*(grain-.5);
         base=mix(vec3(.16,.145,.115),base,smoothstep(.04,.90,Y+.22*RING(12.,3.)));
   } else {
            // The painted bark the user picked (2026-12-24): broad wandering
            // plates, soft dark valleys, long brush streaks. Colour only: its
            // screen-space relief drew seams at the mesh's facets and rings.
            // Dark at the root and warmer up the stem; detail fades before it
            // can alias.
            float wob=.70*RING(3.,.35)+.22*sin(Y*.6+A*2.)+.15*RING(8.,.9);
            float ph=A*((limb ? 4. : 7.)/6.2831853)+wob+Y*.04,fw=fwidth(ph);
            float near=1.-smoothstep(.15,.45,fw);
            float f=fract(ph),across=abs(f-.5)*2.;
            float gw=.30+.22*RING(6.,.7);
            float valley=(1.-smoothstep(0.,gw+fw*1.5,1.-across))*mix(.45,1.,near);
            float crest=sin(3.1416*f);
            float brush=RING(23.,.22),streak=RING(41.,.30),grain=RING(52.,5.);
            float rise=smoothstep(-.2,3.5,Y);
            vec3 dark=vec3(.115,.076,.052),warm=vec3(.285,.188,.118),lift=vec3(.430,.310,.200);
            base=mix(dark,warm,.42+.42*rise+.20*(brush-.5));
            base*=1.+near*(.18*(streak-.5)+.06*(grain-.5));
            base=mix(base,lift,.50*near*smoothstep(.40,1.,crest)*(.4+.6*streak));
            base=mix(base,vec3(.045,.029,.022),valley*.82);
      if(vTint.x>.05 && vTint.x<.10) base*=vec3(1.05,.98,.86); else if(vTint.x>.1) base*=vec3(.90,.76,.66);
   }
   return base*(.62+.38*vTint.z);
}
#undef RING
#endif
vec3 blockLight(vec3 tint){
  // Sloped ground has a normal of its own at every corner, which shortens
  // between them: the scale comes from the model, not from its length.
  float scale=1./max(length(pc.model[0].xyz),.0001);
  vec3 n=normalize(vNormal),p=vWorldPos*scale;
  // Heights in scene metres, whatever lift the loaded scene was given.
  float lift=pc.model[3].y*scale,eyeY=NY_CAM_POS.y*scale-lift;
  p.y-=lift;
  vec3 offset=(vWorldPos-NY_CAM_POS)*scale;
  float dist=max(.001,length(offset));
  vec3 ray=offset/dist;
  int kind=int(vUV.x+.5), info=int(vUV.y+.5);
  int detail=(info>>3)&15, level=info>>7;
  float shelter=float(info&7);
  // The smooth skin of the land and its trees (SOFT in voxel/terrain.ny).
  bool soft_=detail==15 && (kind<20 || kind>23);
  int style=int(pc.bsdf0Packed>>29);
  // Undo the simple renderer's stepped haze before shading in linear light.
  const float mist[7]=float[7](0.,0.,0.,.07,.17,.33,.52);
  float veil=mist[clamp(level,0,6)];
  tint=max(vec3(0.),(tint-veil*vec3(178.,201.,226.)/255.)/(1.-veil));
  // Rooms inside a far cliff carry the darkness of their depth in the vertex
  // colour. From outside they read as holes, so most of it lifts with distance.
  if(shelter>2. && kind<20) tint/=mix(1.,mix(.72,.36,smoothstep(3.,6.,shelter)),smoothstep(24.,110.,dist));
  float cover=max(scene.sunColor.w,float((pc.alphaPacked>>3u)&31u)/31.);
  float phase=float((pc.alphaPacked>>8u)&65535u)*(6.2831853/65536.),calm=cover;
#ifdef NY_BLOCK_WORLD
  cover=localCloud(p.xz,phase*162.97466,cover);
#endif
  vec3 sun=skySun(scene.sun),key=sunDirection(scene.sun.xyz);
  float day=smoothstep(-.15,.09,sun.y),storm=smoothstep(.53,1.,cover);
  float dusk=day*(1.-smoothstep(.01,.46,sun.y));
  // Turf and snow are lit as the slope they lie on, not as steps.
  bool plant=kind==28;
  bool turf=(kind>=4 && kind<=6) || plant;
  // Blades and flowers come from meadow.glsl: seed, height or petal, shade at
  // the foot, and which part of the plant.
  int part=plant ? int(vTangent.w+.01) : 0;
  if(plant) n=normalize(vec3(n.x,abs(n.y)+.4,n.z));
#ifdef NY_BLOCK_TREE
  bool crown=kind==29;
  vec3 painted=crown ? leafPaint(vTangent,vUV2,tint.r,n.y) : barkPaint(vTangent,vUV2);
  if(dot(n,ray)>.2) n=-n;
#endif
  float stone=0.,ledge=0.;
#ifdef NY_BLOCK_WORLD
  if(kind==27 && detail==0){
    float px=max(length(dFdx(p)),length(dFdy(p)))*.7;
    float size=max(log2(max(px*4.5,.001)),1.),step_=floor(size),next=smoothstep(.15,.95,size-step_);
    float b=exp2(step_),soft=clamp(px/b*.85,.025,.34);
    vec4 near_=stairs(p,n,ray,b,soft),far_=next>0. ? stairs(p,n,ray,b*2.,soft*.55) : near_;
    vec4 face=mix(near_,far_,next);
    // Turf and snow keep the light of their slope, as they do up close.
    float gentle=clamp(max(vUV2.x,step(.75,min(tint.r,min(tint.g,tint.b)))),0.,1.);
    float fade=(1.-smoothstep(6500.,18000.,dist))*(1.-.50*smoothstep(.24,.68,px/b));
    vec3 cut=mix(face.xyz,normalize(face.xyz*.78+n*.42+vec3(0.,.52,0.)),gentle);
    ledge=(1.-face.y)*fade*mix(.11,.24,gentle); stone=face.w*fade;
    n=normalize(mix(n,cut,fade*.78));
  }
#endif
#ifdef NY_BLOCK_WORLD
  float curve=globe(eyeY);
  if(curve>0.){
    // The far side of the globe leans away, into its evening.
    float r=length(offset.xz),a=min(r*curve/GLOBE,2.4);
    vec2 away=offset.xz/max(r,.001);
    float side=dot(n.xz,away);
    n=vec3(n.xz+away*(side*(cos(a)-1.)+n.y*sin(a)),n.y*cos(a)-side*sin(a));
  }
#endif
  float facing=max(0.,dot(n,key));
#ifdef NY_BLOCK_TREE
  // Light wraps round a crown and falls in soft painted steps.
  if(crown){ facing=max(0.,(dot(n,key)+.40)/1.40); facing=mix(facing,(floor(facing*3.)+smoothstep(.35,.65,fract(facing*3.)))/3.,.55); }
#endif
  float open=1.-smoothstep(1.,5.,shelter);
  // Cave mouths in a far slope are a deeper shade of it, not black holes.
  float away=blockRoofed() ? 0. : smoothstep(16.,90.,dist);
  open=max(open,.62*away);
  // Debug pictures of the block world (style.blocks in effects/style.ny).
  int picture=int(scene.params.w);
  if(picture>4 && picture<9){
    float form=.55+.45*abs(dot(normalize(vNormal),normalize(vec3(.35,.86,.37))));
    if(picture==5) return vec3(.50+.48*cos(6.2831853*(float(level)*.135+vec3(0.,.33,.67))))*form;
    if(picture==8) return mix(vec3(.05,.06,.16),vec3(1.,.96,.82),open)*form;
    float seed=picture==6 ? dot(floor(p.xz/(16.*exp2(float(level)))),vec2(12.9898,78.233)) : float(kind)*3.71;
    vec3 flat_=.5+.42*cos(6.2831853*(fract(sin(seed)*43758.5453)+vec3(0.,.33,.67)));
    if(picture==6){ vec2 b=abs(fract(p.xz/16.)-.5); float w=max(fwidth(p.x),fwidth(p.z))/16.; flat_=mix(flat_,vec3(1.),step(.5-max(w*1.2,.004),max(b.x,b.y))*.8); }
    return flat_*form;
  }
  float toward=max(dot(ray,sun),0.);
  // Warm direct light and cool skylight fall off separately underground.
  vec3 direct=mix(vec3(.12,.19,.36),mix(vec3(1.34,1.13,.84),vec3(1.52,.70,.33),dusk),day);
  // Night sky bounce lifts exposed cliff faces. Keep the existing
  // occlusion for caves and the undersides of overhangs.
  vec3 fill=mix(vec3(.044,.075,.16)+open*vec3(.040,.049,.061),mix(vec3(.31,.44,.70),vec3(.34,.36,.56),dusk),day);
  float sunlit=(1.-.84*storm)*mix(.13,1.,open);
  // Broad moving patches track the wind without a volume march per face.
  vec2 ground=p.xz-key.xz*p.y/max(.22,key.y);
  float shadow=sin(dot(ground,vec2(.029,.013))+phase*49.)
              +.56*sin(dot(ground,vec2(-.017,.041))-phase*4.)
              +.24*sin(dot(ground,vec2(.078,.039))+phase*135.);
  float cloud=smoothstep(.86,1.52,shadow+cover*1.45-.54)*smoothstep(.10,.51,cover);
  float secs=phase*162.97;
#ifdef NY_BLOCK_WORLD
  // The shadow of the very clouds overhead.
  cloudCells=stormCells() ? 1. : 0.;
  if(deckReady()) cloud=(1.-deckShade(p,key,calm,secs))*1.35*(1.-.6*storm);
#endif
  sunlit*=1.-.55*cloud;
#ifdef NY_BLOCK_WORLD
  float walked=1.;
  if(sunMap()>=0 && dist<1000. && kind!=22 && kind!=23 && kind!=25 && dot(normalize(vNormal),key)>0. && sunlit>.02){
    // Stable stratification in world space avoids sparkling under
    // motion when no temporal resolve is active.
    float grain=.5+blockNoise(floor(p*32.))*.65;
    walked=mix(sunWalk(p,normalize(vNormal),key,dist,grain,style==2 && ((kind>=4 && kind<=7) || (kind>=15 && kind<=19)) ? 4.5 : 0.),1.,smoothstep(700.,1000.,dist));
  }
  // Falling water glows from all sides: a shadow only dims it, softly, and
  // never draws the steps of an island on it.
  if(kind==25) walked=mix(.72,1.,smoothstep(-.4,.6,dot(normalize(vNormal),key)));
#ifdef NY_BLOCK_TREE
  // A crown stands in its own shadow map: keep only what falls from others.
  walked=mix(crown ? .72 : .45,1.,walked);
#endif
  sunlit*=walked;
#endif
  float snow=blockSnow();
  vec3 strike=lightning(secs,cover);
  // Three lamps: the sun, the blue sky above, and light thrown back up by
  // the sunny ground. Faces turned from the sun keep colour, not grey.
  vec3 bounce=direct*vec3(.120,.128,.072)*(1.-.75*storm)*(.6-.4*n.y)*open;
  vec3 lit=fill*(.62+.26*n.y)+bounce+direct*(.08+1.12*facing)*sunlit;
  vec3 albedo=srgbToLinear(tint);
  bool land=kind==27;
#ifdef NY_BLOCK_TREE
  albedo=painted;
#endif
  // Lamplight on the walls of a smooth cave comes in place of its turf.
  float lamp=land && soft_ ? max(-vUV2.x,0.) : 0.;
  float footprint=max(length(dFdx(p)),length(dFdy(p)));
  float close=1.-smoothstep(.08,.50,footprint);
  vec3 surface=p-normalize(vNormal)*.002;
  if(land && vUV2.y<0.){
    // Tablelands: the same bands of stone the near blocks are cut from.
    float at=(p.y+8.)/3.,row=floor(at);
    vec3 a=stratum(int(row)),b=stratum(int(row)+(fract(at)>.5 ? 1 : -1));
    float seam=clamp(footprint/3.,0.,1.)*abs(fract(at)-.5);
    vec3 band=mix(mix(a,b,seam),vec3(.60,.27,.115),smoothstep(1.2,5.,footprint));
    albedo=mix(albedo,band*(.80+.20*n.y),min(1.,-vUV2.y)*(1.-smoothstep(.80,.97,n.y)));
  } else if(land && vUV2.y>0.){
    // Woods seen from far off: crowns as soft light and dark, not a flat green.
    // Clumps from noise: crossed waves lined up into a weave from the air.
    float seen=1.-smoothstep(1.2,5.,footprint);
    float crowns=clamp((fxNoise(vec3(p.xz*.17,5.))-.5)*2.6+(fxNoise(vec3(p.xz*.41,9.))-.5)*1.5*(1.-smoothstep(.5,2.,footprint)),-1.,1.);
    albedo*=1.+vUV2.y*(.30*crowns*seen-.10);
  }
  if(land){
    // Bare slopes carry the dark seams of the rock, plus macro relief at orbital scale.
    float bare=(1.-max(vUV2.x,0.))*(1.-smoothstep(.55,.80,n.y))*step(-.5,vUV2.y),k=fract((p.y+8.+2.2*sin(p.x*.031+1.7*sin(p.z*.023))+1.1*sin(p.z*.071))/20.);
    float soft=min(.2,footprint*.05)+.01;
    albedo*=1.-.17*bare*smoothstep(.25-soft,.25+soft,k)*(1.-smoothstep(.5-soft,.5+soft,k));
    float macroFade=smoothstep(1.5,14.,footprint)*(1.-smoothstep(45.,140.,footprint));
    if(macroFade>0.){
      float ridge=(fxNoise(vec3(p.xz*.0045,3.7))-.5)*1.4+(fxNoise(vec3(p.xz*.015,11.3))-.5)*.9;
      albedo*=1.+macroFade*clamp(ridge,-.24,.24)*(.55+.45*(1.-n.y));
    }
  }
  float bloomPatch=0.;
  if(turf || (land && vUV2.x>0.)){
    // One meadow: broad drifts of colour run over every kind of grass and
    // down its steps, so neither biome borders nor ledges show as bands.
    vec2 q=p.xz+.35*p.y;
    float drift=.5+.25*sin(dot(q,vec2(.043,.021))+1.7*sin(q.y*.017))+.25*sin(dot(q,vec2(-.028,.061))+1.3*sin(q.x*.023));
    // Patches some fifteen metres wide, gone before a pixel spans one.
    float fleck=.5+clamp((fxNoise(vec3(q*.085,2.))-.5)*1.9,-.5,.5)*(1.-smoothstep(2.5,9.,footprint));
    float swale=smoothstep(.22,.80,drift*.68+fleck*.32);
    vec3 meadow=mix(vec3(.042,.185,.092),vec3(.265,.393,.077),swale);
    bloomPatch=smoothstep(.48,.82,fleck)*smoothstep(.24,.56,drift);
    albedo=mix(albedo,meadow*(.87+.22*fleck),land ? .62*vUV2.x : .62);
  }
  float thin=0.;
  if(plant){
    // Deep at the root among the others, light and yellow at the tip.
    thin=part==1 ? smoothstep(.10,1.,vUV2.x) : .5;
    float seed=vTangent.x;
    albedo*=mix(vec3(.93,.95,.93),vec3(1.36,1.28,1.02),thin)*mix(.90,1.10,seed)*mix(1.,vTangent.z,.5);
    albedo*=1.-.07*(1.-abs(vUV2.y));
    if(part==15) albedo=(seed<.46 ? vec3(.80,.76,.62) : seed<.72 ? vec3(.86,.48,.06) : seed<.795 ? vec3(.17,.27,.80)
      : seed<.90 ? vec3(.46,.32,.74) : vec3(.80,.26,.38))*(.80+.25*vTangent.y);
    else if(part==17) albedo=vec3(.86,.52,.08);
  }
  if(land && soft_ && footprint<.6){
    // Smooth ground near the eye: beds and patches of rock on the slopes,
    // soft tone in the soil, all from one field in space.
    float near_=1.-smoothstep(.05,.6,footprint),bare=1.-max(vUV2.x,0.);
    float bend=fxNoise(surface*vec3(.23,.17,.23)),layer=surface.y*.62+1.9*bend+.35*fxNoise(surface*.9);
    float chip=fract(layer)-.5,steep=1.-smoothstep(.62,.88,n.y);
    float split=(1.-smoothstep(.02,.09+footprint*.6,abs(chip)))*steep*smoothstep(.35,.6,fxNoise(surface*.31+4.));
    albedo*=1.+near_*(bare*(split*(chip<0. ? -.09 : .05)));
    albedo*=1.+near_*(.26*(fxNoise(surface*.8)-.5)+.14*(fxNoise(surface*3.1+7.)-.5)+.10*(fxNoise(surface*11.)-.5)*(1.-smoothstep(.01,.06,footprint)));
  }
  if(style==3 && n.y>.9 && abs(p.y)<.25 && (land || kind==26)){
    // The plane of the model studio: a calm grid of single blocks and of
    // eight, and the axis strokes are mirrored over.
    vec2 w=max(fwidth(p.xz),vec2(.0005));
    vec2 one=abs(fract(p.xz*2.-.5)-.5)/(w*2.),eight=abs(fract(p.xz*.25-.5)-.5)/(w*.25);
    float a=(1.-clamp(min(one.x,one.y),0.,1.))*(1.-smoothstep(.02,.12,footprint));
    float b=(1.-clamp(min(eight.x,eight.y)-.4,0.,1.))*(1.-smoothstep(.2,1.1,footprint));
    albedo=mix(vec3(.255,.285,.330),vec3(.40,.44,.50),max(a*.45,b));
    albedo=mix(albedo,vec3(.90,.24,.20),1.-clamp(abs(p.x)/w.x-.8,0.,1.));
    albedo=mix(albedo,vec3(.20,.42,.92),1.-clamp(abs(p.z)/w.y-.8,0.,1.));
  }
  if((turf || (land && vUV2.x>.05)) && footprint<8.){
    // The wind made visible: bands of bent, silvery grass race over the
    // meadows, on the blades close by and on the open land far away.
    float t=float((pc.alphaPacked>>8u)&65535u)/64.;
    vec2 w=vec2(.83,.56),s=vec2(-w.y,w.x);
    float run=dot(p.xz,w)-t*7.5,off=dot(p.xz,s);
    float band=.5+.5*sin(run*.115+1.5*sin(off*.034+t*.10)+.8*sin(off*.081-t*.13));
    float ripple=.5+.5*sin(run*.52+1.9*sin(off*.19)+2.2*band);
    float blow=smoothstep(.52,.98,band)*(.55+.45*ripple);
    float held=part>1 ? 0. : (plant ? .25+.75*thin : (land ? vUV2.x : 1.)*.62);
    albedo*=1.+vec3(.27,.30,.24)*blow*held*(1.-smoothstep(3.,8.,footprint));
  }
  albedo*=(1.+.13*stone)*(1.-ledge);
  if(style==2 && (land || plant || (kind>=4 && kind<=7) || (kind>=15 && kind<=19))){
    // Natural pigments: greens lean to olive, everything loses some colour.
    float grey=dot(albedo,vec3(.30,.55,.15));
    vec3 calm=mix(vec3(grey),albedo,.88);
    calm*=mix(vec3(1.),vec3(1.05,.97,.88),clamp((albedo.g-max(albedo.r,albedo.b))*6.,0.,1.));
    albedo=calm;
  }
  vec3 cell=floor(surface*2.);
  float grain=soft_ ? fxNoise(surface*1.9+3.)-.5 : blockNoise(cell);
  if(!land && !soft_ && level==0 && close>0. && (kind<20 || kind==24 || kind==26)){
    // Project in block space, including across chunk seams. Resolve a
    // narrow lit lip and a recessed lower edge only while a block spans
    // enough pixels. Merged quads need no extra vertices or textures.
    vec3 face=normalize(vNormal);
    vec2 uv=abs(face.y)>.9 ? surface.xz : vec2(abs(face.x)>.9 ? surface.z : surface.x,surface.y);
    vec2 local=fract(uv*2.);
    vec2 edge=min(local,1.-local);
    float aa=clamp(footprint*2.,.003,.14);
    // Filter the bevel before the projected lip becomes subpixel.
    float resolved=1.-smoothstep(.022,.115,footprint);
    float rim=(1.-smoothstep(.006,.024+aa,min(edge.x,edge.y)))*(1.-smoothstep(.012,.065,footprint));
    float faceLight=dot(vec2(abs(face.x)>.9 ? key.z : key.x,abs(face.y)>.9 ? key.z : key.y),
                        smoothstep(vec2(.0),vec2(.055+aa),local)-smoothstep(vec2(.0),vec2(.055+aa),1.-local));
    float side=abs(face.y)<.5 ? 1. : 0.;
    float lip=side*resolved*smoothstep(.89-aa*.25,1.,local.y);
    float foot=side*resolved*(1.-smoothstep(.0,.28,local.y));
    float hard=(kind==1 || kind==2 || kind==24 || (kind>=8 && kind<=12)) ? 1. : .35;
    albedo*=1.+hard*(.16*lip-.20*foot+(.26*faceLight-.11)*rim)*close;
    // The sediment crosses merged faces. Adjacent blocks share a bed,
    // with a smaller, cell-locked shift between ochre and slate.
    if(kind==1 || kind==2 || kind==24 || (kind>=8 && kind<=12)){
      float bed=sin(surface.y*2.15+.32*sin(dot(surface.xz,vec2(.21,.14))));
      albedo*=1.+close*(vec3(.076,.028,-.036)*bed+vec3(.09,.035,-.06)*grain);
    }
    // Warm end grain on cut timber, cool mineral flecks in stone, and
    // fine wind ripples on sand. Filter each frequency before it aliases.
    float fine=1.-smoothstep(.006,.036,footprint);
    if(kind==14 && side==0.){
      vec2 q=local-.5;
      float ring=length(q*vec2(1.,.87))+.018*sin(q.x*17.+grain);
      albedo*=vec3(1.38,1.24,1.05)*(1.+.14*fine*sin(72.*ring+grain*5.));
    } else {
      // One pattern a material, still and quiet: broad patches, soft contrast.
      float pixels=1.-smoothstep(.014,.055,footprint);
      if(pixels>0. && !(kind>=15 && kind<=19)){
        vec3 up=abs(face.y)>.5 ? vec3(0.,0.,-1.) : vec3(0.,1.,0.);
        vec3 grid=vec3(3.2,5.4,3.2); float deep=.15,bright=.10;
        if(kind==2 || kind==24){ grid=vec3(2.4,7.,2.4); deep=.17; }
        else if(kind==3){ grid=vec3(6.5); deep=.16; bright=.07; }
        else if(kind==7){ grid=vec3(1.3,6.,4.6); deep=.07; bright=.05; }
        else if(kind>=8 && kind<=12){ grid=vec3(.9,9.,.9); deep=.13; bright=.07; }
        else if(kind==13){ grid=vec3(2.2); deep=.045; bright=.03; }
        else if(kind==14){ grid=vec3(9.,.9,9.); deep=.26; bright=.0; }
        else if(kind==26){ grid=vec3(2.8,4.2,2.8); deep=.08; bright=.06; }
        else if(kind<=6){ grid=side>0. ? vec3(9.,1.6,9.) : vec3(4.4); deep=side>0. ? .13 : .10; bright=.03; }
        vec2 pattern=blockFace(surface,grid,up);
        albedo*=1.+pixels*(deep*pattern.x+bright*clamp(pattern.y*1.5,-1.,1.));
      }
    }
  }
  if(close>0. && !plant){
    float fine=1.-smoothstep(.016,.095,footprint);
    float speck=soft_ ? (fxNoise(surface*13.)-.5)*fine : 0.;
    float variation=.12*grain+.095*speck;
    if(kind>=4 && kind<=6){
      // Blades hang down the sides and darken only a little at the foot.
      float side=1.-abs(vNormal.y)/max(length(vNormal),.0001);
      float blade=blockNoise(floor(vec3(surface.x*16.,0.,surface.z*16.)));
      float foot=1.-fract(surface.y*2.)+.38*blade*fine;
      // A stepped slope is still one meadow: the foot of each step is only
      // a little deeper in colour. Bare earth here drew brown contour lines.
      albedo*=1.-vec3(.13,.09,.15)*side*smoothstep(.33,.80,foot)*close;
      variation=.11*grain+.21*speck+.10*side*blade*fine;
      if(side<.5 && fine>0. && level==0){
        vec2 tile=floor(surface.xz*4.);
        float seed=blockNoise(vec3(tile,cell.y));
        vec2 leaf=floor(fract(surface.xz*4.)*4.);
        if(seed<0.) leaf.x=3.-leaf.x;
        bool tip=(leaf.x==1. && leaf.y==2.) || (leaf.x==2. && leaf.y==1.);
        float tuft=smoothstep(.20,.42,abs(seed))*fine*close;
        // A sparse two-tone flower or a fallen leaf occupies one
        // four-pixel tuft. The whole cluster shares one stable seed.
        if(abs(seed)>.415 && bloomPatch>.08){
          float petal=float((leaf.x==2. && leaf.y==2.) || tip);
          vec3 pigment=seed>0. ? vec3(1.,.69,.13) : vec3(.87,.86,.72);
          albedo=mix(albedo,pigment,petal*tuft*bloomPatch*.86);
        }
      }
    } else if(kind==14 && abs(normalize(vNormal).y)<.5){
      variation+=soft_ ? .67*(fxNoise(surface*vec3(9.,.8,9.))-.5) : 0.; variation*=(1.-smoothstep(.012,.048,footprint));
    } else if(kind==1 || kind==2 || kind==24 || kind==26 || (kind>=8 && kind<=12)){
      // Broad soft patches over one grid of eight pixels to a block.
      variation=.07*grain+.10*speck
               +.30*(fxNoise(surface*vec3(1.1,1.7,1.1))-.5)+.16*(fxNoise(surface*3.4+9.)-.5);
    } else if(kind>=15 && kind<=19){
      // Leaflets over the whole crown, on one field for all its faces. Up
      // close light falls through the gaps between them; further out the
      // gaps close and only their shade remains.
      vec3 fn=abs(normalize(vNormal));
      vec2 q=fn.y>.6 ? surface.xz : (fn.x>.6 ? surface.zy : surface.xy);
      float detail_=1.-smoothstep(.020,.075,footprint),soft=.5+.5*fxNoise(surface*1.3);
      vec4 leaf_=vec4(.4,0.,0.,0.);
      if(detail_>0.) leaf_=leaflets(q,fn.y>.6 ? 11. : (fn.x>.6 ? 23. : 41.));
      float gap=smoothstep(1.,1.12,leaf_.x);
      if(soft_ && vUV2.x>1.5){
        // A spray of leaves beyond the crown: single leaves, thinning to its rim.
        vec2 c=vUV2-2.5; float rim=length(c*vec2(1.9,1.8));
        leaf_=leaflets(c*1.7+floor(surface.xz*.7)*3.1,17.);
        gap=step(1.,leaf_.x+.55*smoothstep(.45,1.,rim));
        if(gap>.5 || rim>1.) discard;
        soft=.75+.25*fxNoise(surface*1.3);
      } else
      if(gap>.5 && kind!=16){
        // Keep distant crowns opaque instead of toggling one-pixel holes.
        if(footprint<.009) discard;
        albedo*=mix(.32,1.,smoothstep(.009,.042,footprint));
      }
      float shade=mix(1.,(.80+.52*leaf_.y+.26*leaf_.w)*(1.+.22*(1.-min(leaf_.x,1.)))*(1.-.22*(1.-smoothstep(.0,.10+footprint*4.,abs(leaf_.z)))),detail_);
      shade*=1.-.45*gap*detail_;
      albedo*=shade*(.72+.42*soft);
      albedo=mix(albedo,albedo*vec3(1.22,1.10,.86),smoothstep(.1,.45,leaf_.y)*detail_);
      variation=.05*grain;
    }
    albedo*=1.+close*variation;
  }
  if(turf && part<2){
    // Cool the shadows at the roots and keep yellow tips below clipping.
    albedo*=mix(vec3(.69,.66,.82),vec3(.83,.78,.88),thin);
  }
  lit+=vec3(.70,.80,1.)*strike.x*(.5+.5*n.y)*open*1.6;
  // Rain darkens everything it reaches and lays a sheen on level ground.
  float soaked=rainAmount(cover)*(1.-snow)*open;
  if(kind<20 || kind==24 || kind>=26){
    float depth=float((pc.bsdf3Packed>>16u)&255u)/255.;
    float layer=settledSnow(depth,p.xz,n.y,open);
    albedo=mix(albedo,vec3(.76,.83,.92),layer);
    soaked*=1.-layer;
  }
  if(kind<20 || kind==24 || kind>=26) albedo*=1.-.42*soaked*(.55+.45*max(n.y,0.));
  vec3 color=albedo*lit;
  if(soaked>0. && vNormal.y>.5*scale && (kind<20 || kind==24)){
    // Rings where drops land, close by; puddles by broad patches.
    vec3 up=vec3(0.,1.,0.);
    float pool=smoothstep(.45,.75,.5+.5*sin(p.x*.83+1.7*sin(p.z*.61))*sin(p.z*.71-1.3*sin(p.x*.47)));
    if(close>0.){
      vec2 g=p.xz*3.1,c=floor(g),f=fract(g)-.5;
      float h=fract(sin(dot(c,vec2(127.1,311.7)))*43758.5453),age=fract(secs*1.4+h*7.);
      float r=length(f-(h-.5)*.4),ring=sin((r-age*.45)*42.)*exp(-abs(r-age*.45)*18.)*(1.-age);
      up.xz+=close*ring*.45*f/max(r,.05);
    }
    vec3 back=reflect(ray,normalize(up)); back.y=max(back.y,.02);
    float grazing=pow(1.-clamp(-ray.y,0.,1.),4.);
    color+=min(skyRadiance(normalize(back),sun,cover),vec3(.42,.47,.52))*soaked*(.03+.34*grazing)*mix(.18,1.,pool);
  }
  // Behind water stands the finished picture, when this pass has one.
  int behind=sceneColorTexIndex();
  bool clearView=behind>=0 && behind<1024;
  if(kind==20 && abs(normalize(vNormal).y)<.5 && p.y>-7.6)
    // The riser of a step in a stream: a small cascade, not a wall of water.
    return fallFace(p,ray,n,fill+direct*sunlit*.75,direct*sunlit,sun,secs,dist,footprint,vec3(.25,.5,.4),behind,
                    aerial(p,offset,ray,dist,eyeY,cover,storm,secs,calm,open,direct*sunlit,sun,toward));
  if(kind==20 && p.y>-7.6)
    return streamFace(p,ray,vUV2.x,fill+direct*sunlit*.75,sun,cover,secs,dist,footprint,behind,
                      aerial(p,offset,ray,dist,eyeY,cover,storm,secs,calm,open,direct*sunlit,sun,toward));
  if(kind==20 || kind==21) return waterFace(kind,detail,level,p,ray,vNormal,tint,lit,direct*sunlit,sun,key,
                                            vec4(day,storm,cover,secs),vec4(dist,footprint,scale,lift),eyeY,behind,open,calm);
  if(kind==25){
    return fallFace(p,ray,n,fill+direct*sunlit*.75,direct*sunlit,sun,secs,dist,footprint,clamp(tint,0.,1.),behind,
                    aerial(p,offset,ray,dist,eyeY,cover,storm,secs,calm,open,direct*sunlit,sun,toward));
  } else if(kind==23){
    // Lava: dark plates drift on a bright melt.
    vec2 q=floor(p.xz*4.)/4.+vec2(secs*.05,-secs*.03);
    float plate=.5+.25*sin(dot(q,vec2(1.3,.7))+2.*sin(q.y*.8))+.25*sin(dot(q,vec2(-.9,1.7))+1.6*sin(q.x*1.1));
    float hot=1.-smoothstep(.30,.66,plate+.22*grain*close);
    color=mix(vec3(.10,.012,.006),mix(vec3(.85,.075,.004),vec3(1.9,.52,.035),hot),.10+.90*hot);
  } else if(kind==22){
    vec3 hue=crystalTint(p);
    color=(hue*(.55+.55*dot(albedo,vec3(.34)))+vec3(.10)*hue.g)*2.1*(1.+.08*sin(phase*241.+grain*5.));
  } else if(kind>=15 && kind<=19){
    // Thin leaves pass low sunlight through the crown.
    color+=albedo*vec3(1.05,1.18,.55)*direct*sunlit*.24*(.4+.6*pow(toward,2.));
    color+=albedo*direct*sunlit*(.21+.90*pow(toward,4.))*(1.-facing);
#ifdef NY_BLOCK_TREE
  } else if(crown){
    // Leaves pass the sun behind them: a warm rim against the light.
    color+=albedo*vec3(1.05,1.18,.55)*direct*sunlit*(.16+.42*max(0.,-dot(n,key))+1.5*pow(toward,3.))*.48;
#endif
  } else if(plant){
    color+=albedo*vec3(1.10,1.20,.55)*direct*sunlit*thin*(.22+.95*pow(toward,4.));
  } else if(kind==13){
    color+=vec3(.72,.86,1.)*sunlit*day*pow(max(dot(reflect(ray,n),key),0.),24.)*.25;
  }
  if(lamp>0.) color+=crystalTint(p)*lamp*lamp*(.07+sqrt(albedo)*.83)*1.15;
  if(detail>0 && detail<15 && (kind<20 || kind==24 || kind==26)){
    float energy=float(detail)/6.;
    color+=crystalTint(p)*energy*energy*(.07+sqrt(albedo)*.83)*1.15;
  }
  if((pc.alphaPacked&4u)!=0u && eyeY< -8.02){
    // Seen from under water: red goes first, then everything sinks to teal.
    float wet=p.y< -8.02 || ray.y<=0. ? dist : min(dist,(-8.-eyeY)/ray.y);
    vec3 deep=waterVolume(ray,sun,day,storm,-8.-eyeY,secs);
    if(p.y< -8.02){
      // The net of light on the bed, fading with depth.
      vec2 q=p.xz-key.xz*(p.y+8.)/max(key.y,.3);
      color*=1.+1.1*causticNet(q*.5,secs)*(1.-smoothstep(.06,.5,footprint))*max(n.y,.12)*day*(1.-storm)*exp((p.y+8.)*.10);
    }
    // Slow suspended flecks, occluded by the nearest surface.
    float flecks=0.;
    for(int i=0;i<3;i++){
      float r=1.3+float(i)*1.8;
      if(r>=wet) break;
      vec3 q=(p-ray*(dist-r))*1.8+vec3(.036,.064,-.027)*secs;
      float seed=blockNoise(floor(q));
      vec3 c=fract(q)-.5-.29*sin(seed*vec3(132.,411.,292.)+secs*.31);
      flecks+=(1.-smoothstep(.003,.022+.004*float(i),length(c)))*smoothstep(.06,.48,seed);
    }
    return displayEncode(mix(deep,color,exp(-wet*vec3(.135,.038,.033)))+vec3(.27,.44,.47)*flecks,gl_FragCoord.xy);
  }
  // Continuous aerial perspective independent of chunk size. Keep nearby
  // caves dark, even when looking directly into the afternoon sun.
  // Damp mineral band above the high-water mark, broken by the grain.
  if(kind<=9 || kind==24 || kind==26){
    float damp=(1.-smoothstep(.08,.72,p.y+8.+grain*.18))*smoothstep(-.2,.0,p.y+8.)*open;
    color*=1.-damp*vec3(.29,.22,.16);
  }
  vec4 haze=aerial(p,offset,ray,dist,eyeY,cover,storm,secs,calm,open,direct*sunlit,sun,toward);
  color=mix(color,haze.rgb,haze.a);
  // One bad number would leave a black hole in the land: show air instead.
  if(!(dot(color,vec3(1.))>=0. && dot(color,vec3(1.))<1e5)) color=fill;
  return displayEncode(color,gl_FragCoord.xy);
}
#endif
#ifdef NY_BLOCK_VEIL
// Clouds and falling water between the eye and the finished picture, once
// for each pixel. The sky draws its own.
void main(){
  pc=pcg;
  float nearPlane=uintBitsToFloat(pc.bsdf1Packed),farPlane=uintBitsToFloat(pc.bsdf2Packed);
  float d=texelFetch(texSamplers[nonuniformEXT(pc.bsdf0Packed>>16)],ivec2(gl_FragCoord.xy),0).r;
  if(d<=0. || nearPlane<=0.) discard;
  // Rows of the view projection solve for the direction with unit depth.
  mat4 m=transpose(pc.vp);
  vec2 at=gl_FragCoord.xy/vec2(textureSize(texSamplers[nonuniformEXT(pc.bsdf0Packed>>16)],0));
  vec3 a=m[0].xyz,b=m[1].xyz,c=m[3].xyz,bc=cross(b,c);
  vec3 ray=((at.x*2.-1.)*bc+(1.-at.y*2.)*cross(c,a)+cross(a,b))/dot(a,bc);
  float along=length(ray); ray/=along;
  float scale=max(length(vNormal),.0001);
  float dist=nearPlane*farPlane/(d*(farPlane-nearPlane)+nearPlane)*along*scale;
  vec3 eye=NY_CAM_POS*scale; eye.y-=pc.model[3].y*scale;
  float cover=max(scene.sunColor.w,float((pc.alphaPacked>>3u)&31u)/31.);
  float secs=float((pc.alphaPacked>>8u)&65535u)/64.;
  float weatherHere=localCloud(eye.xz,secs,cover);
  float rain=blockRoofed() ? 0. : rainAmount(weatherHere),snow=blockSnow();
  vec3 sun=skySun(scene.sun),color=vec3(0.);
  float shown=0.;
  if(deckReady() && (eye.y>330. || eye.y+ray.y*dist>330.)){
    float grain=fract(52.9829189*fract(dot(gl_FragCoord.xy,vec2(.06711056,.00583715))));
    cloudCells=stormCells() ? 1. : 0.;
    vec4 deck=cloudDeck(eye,ray,dist,sun,stormCells() ? skyCover(eye,ray,secs,cover) : cover,secs,grain);
    shown=1.-deck.a;
    if(shown>.002) color=displayEncode(deck.rgb/shown,gl_FragCoord.xy);
    // The land fades into the horizon with distance; so does cloud over it.
    shown*=1.-smoothstep(.78,.98,dist/blockReach());
  }
  if(dist>100. && (pc.bsdf3Packed&8192u)!=0u){
    vec3 mid=eye+ray*min(720.,dist*.55);
    float sheet=rainAmount(localCloud(mid.xz,secs,cover))*smoothstep(100.,940.,dist)
                *(1.-smoothstep(140.,490.,mid.y))*.34;
    float both=shown+(1.-shown)*sheet;
    if(both>0.) color=(color*shown+vec3(.48,.57,.67)*sheet*(1.-shown)*(.28+.72*smoothstep(-.15,.09,sun.y)))/both;
    shown=both;
  }
  if(rain>0.){
    float day=smoothstep(-.15,.09,sun.y),drop=min(rainVeil(ray,dist,eye,secs,snow)*rain*mix(.22,.85,snow),1.);
    vec3 tint=mix(vec3(.30,.35,.46),vec3(.80,.86,.92),day);
    float both=1.-(1.-shown)*(1.-drop);
    if(both>0.) color=(color*shown*(1.-drop)+tint*drop)/both;
    shown=both;
  }
  if(shown<=.002) discard;
  outColor=vec4(color,shown);
}
#elif defined(NY_BLOCK_WORLD)
void main(){
  pc=pcg;
#ifdef NY_BLOCK_FADE
  // One level of detail turns into the next through complementary noise:
  // the finer one keeps what the coarser one drops. TAA makes it a blend.
  float shown=float((pc.alphaPacked>>24)&127u)/127.;
  vec2 at=gl_FragCoord.xy+5.588238*float((pc.alphaPacked>>8)&63u);
  float grain=fract(52.9829189*fract(dot(at,vec2(.06711056,.00583715))));
  if((pc.alphaPacked>>31)!=0u ? grain<1.-shown : grain>=shown) discard;
#endif
  outColor=vec4(blockLight(vColor.rgb),1.);
}
#else
void main(){
#ifndef NY_SMALL_RASTER_SHADE
  pc = pcg ;
  if((pc.isMask & 0x10000000) != 0){
    // The model matrix is vertex-only. Read the actual material words from
    // the SSBO instead of copying the complete per-part record.
    pc.isMask = pcg.isMask & ~0x10000000 ;
    pc.isUnlit = int(parts[vPartIdx].m[1]) ;
    pc.baseColor = parts[vPartIdx].m[2] ;
    pc.material = parts[vPartIdx].m[3] ;
    pc.bsdf4Packed = parts[vPartIdx].m[6] ;
    pc.bsdf5Packed = parts[vPartIdx].m[7] ;
    pc.emissivePacked = parts[vPartIdx].m[11] ;
    pc.emissiveTexIndex = parts[vPartIdx].m[12] ;
    pc.baseTexIndex = parts[vPartIdx].m[13] ;
    pc.alphaPacked = parts[vPartIdx].m[14] ;
    pc.occlusionTexIndex = parts[vPartIdx].m[15] ;
    pc.bsdf0Packed = parts[vPartIdx].m[16] ;
    pc.bsdf1Packed = parts[vPartIdx].m[17] ;
    pc.bsdf2Packed = parts[vPartIdx].m[18] ;
    pc.bsdf3Packed = parts[vPartIdx].m[19] ;
    pc.baseUvXf0 = parts[vPartIdx].m[20] ;
    pc.baseUvXf1 = parts[vPartIdx].m[21] ;
    pc.normalUvXf0 = parts[vPartIdx].m[22] ;
    pc.normalUvXf1 = parts[vPartIdx].m[23] ;
    pc.mrUvXf0 = parts[vPartIdx].m[24] ;
    pc.mrUvXf1 = parts[vPartIdx].m[25] ;
    pc.occlusionUvXf0 = parts[vPartIdx].m[26] ;
    pc.occlusionUvXf1 = parts[vPartIdx].m[27] ;
    pc.emissiveUvXf0 = parts[vPartIdx].m[28] ;
    pc.emissiveUvXf1 = parts[vPartIdx].m[29] ;
    pc.normalTexIndex = parts[vPartIdx].m[30] ;
    pc.mrTexIndex = parts[vPartIdx].m[31] ;
  }
#endif
#ifndef NY_SMALL_RASTER_SHADE
  // A body standing in a world gate is cut at its upright plane. The plane
  // (heading, distance) travels in the emissive UV words of those draws.
  if((uint(pc.isMask) & 0x08000000u) != 0u){
    float heading = uintBitsToFloat(pc.emissiveUvXf0) ;
    if(vWorldPos.x*cos(heading)+vWorldPos.z*sin(heading) < uintBitsToFloat(pc.emissiveUvXf1)){ discard ; }
    pc.emissiveUvXf0 = 0u ;
    pc.emissiveUvXf1 = 0u ;
  }
#endif
  bool vertexColorPrimary = (pc.baseTexIndex & 0x40000000u) != 0u ;
  bool vertexColorMultiply = (pc.baseTexIndex & 0x10000000u) != 0u ;
  bool specGlossWorkflow = (pc.baseTexIndex & 0x20000000u) != 0u ;
  bool vertexTextureIndex = (pc.baseTexIndex & 0x04000000u) != 0u ;
  bool vertexPackedMaterial = (pc.baseTexIndex & 0x08000000u) != 0u ;
  bool baseTextureLinear = (pc.baseTexIndex & 0x02000000u) != 0u ;
  vec4 baseTint = ((vertexColorPrimary || vertexColorMultiply) ? vColor : vec4(1.0)) * unpackColor(pc.baseColor) ;
  if(vertexPackedMaterial){
    uvec2 hi=uvec2(round(vColor.ba*255.0));
    baseTint *= unpackColor((vTexIndex>>16u) | (hi.x<<16u) | (hi.y<<24u));
  }
  uint baseIndex = pc.baseTexIndex ;
  if((baseIndex & 0x80000000u) != 0u){
    // UI/font batches carry atlas pages per vertex; glTF meshes with no
    // authored base texture leave this slot at zero and stay white.
    uint vertexIndex = vTexIndex & 0xFFFFu ;
    baseIndex = (vertexTextureIndex && vertexIndex < 1024u) ? vertexIndex : 0xFFFFFFFFu ;
  } else {
    baseIndex = baseIndex & 0xFFFFu ;
  }

  vec4 tex = vec4(1.0) ;
  vec2 baseUV = baseUv() ;
  bool atlasBase=(pc.baseUvXf1 & 0xc0000000u)==0xc0000000u;
  bool constantBase=(pc.baseUvXf1 & 0xc0000000u)==0x80000000u;
  if(!vertexColorPrimary && baseIndex < 1024u){
    if(atlasBase){
      vec4 rect=vec4(pc.baseUvXf0&65535u,pc.baseUvXf0>>16u,pc.baseUvXf1&16383u,(pc.baseUvXf1>>14u)&16383u);
      baseUV=baseAtlasUv(baseUV,rect,baseIndex);
    }else if(vertexPackedMaterial && vTangent.z>0.0){
      baseUV=baseAtlasUv(baseUV,vTangent,baseIndex);
    }
    tex = (pc.baseTexIndex & 0x00800000u) != 0u ? virtualBaseSample(baseIndex,baseUV) :
          texture(texSamplers[nonuniformEXT(baseIndex)], baseUV);
  }
  else if(!vertexColorPrimary && constantBase){
    tex = unpackColor(pc.baseUvXf0);
    tex.rgb = srgbToLinear(tex.rgb);
  }
  if((pc.baseTexIndex & 0x01000000u) != 0u){
    if((vTexIndex & 0x60000000u) == 0u){
      outColor = vec4(baseTint.rgb, tex.a * baseTint.a) ;
      return ;
    }
    vec3 coverage = tex.rgb * baseTint.a ;
    // The first draw attenuates the destination by (1 - coverage).
    // The second adds the foreground multiplied by that same coverage.
    bool attenuate = (vTexIndex & 0x40000000u) != 0u ;
    outColor = vec4(attenuate ? coverage : baseTint.rgb * coverage, 0.0) ;
    return ;
  }

  // Only explicitly tagged solid effects enter the existing material path.
  // Ordinary solid primitives and effect bands 0..4 keep their unlit route.
  float solidKind=floor((vUV.x+4.0)/8.0);
  bool solidMaterial=pc.isUnlit!=0 && vertexColorPrimary &&
      (pc.alphaPacked&0xffffu)==0xef02u && solidKind>=5.0 && solidKind<=7.0;
  uint alphaMode = solidMaterial ? 0u : (pc.alphaPacked & 3u) ;
  float alphaCutoff = unpackByte(pc.alphaPacked, 8u) ;
  float occStrength = unpackByte(pc.alphaPacked, 16u) ;
  bool extSpecularMap = (pc.alphaPacked & 0x01000000u) != 0u ;
  bool extSpecularColorMap = (pc.alphaPacked & 0x02000000u) != 0u ;
  bool extThicknessMap = (pc.alphaPacked & 0x04000000u) != 0u ;
  bool extIridescenceMap = (pc.alphaPacked & 0x08000000u) != 0u ;
  bool extSpecularHDR = (pc.alphaPacked & 0x10000000u) != 0u ;
  bool extClearcoatMap = (pc.alphaPacked & 0x20000000u) != 0u ;
  bool extSheenColorMap = (pc.alphaPacked & 0x40000000u) != 0u ;
  bool extDiffuseTransmissionColor = (pc.alphaPacked & 0x80000000u) != 0u ;

  bool vertexCoverageMask = alphaMode == 2u && vertexColorMultiply && (baseIndex < 1024u || constantBase) ;
  float rawAlpha = tex.a * baseTint.a ;
  float alphaCoverageRaw = unpackByte(pc.bsdf5Packed, 24u) ;
  float alphaCoverage = alphaCoverageRaw <= 0.0 ? 1.0 : alphaCoverageRaw ;
  // No alpha-to-coverage pipeline is wired, so emulate coverage with stable
  // ordered dithering instead of silently ignoring the extension.
  if(alphaCoverage < 0.999 && alphaMode == 2u){
    if(rawAlpha * alphaCoverage <= bayer4x4(gl_FragCoord.xy)){ discard ; }
  }
  float baseAlpha = alphaMode == 2u ? clamp(rawAlpha, 0.0, 1.0) : 1.0 ;
  if(alphaMode == 1u){
    if(rawAlpha < alphaCutoff){ discard ; }
#ifdef NY_VK_STIPPLE
    // Explicit opt-in bitwise screen door for MASK materials. Prefer the
    // existing material alpha-coverage byte; when it is unset, reuse the
    // authored alpha cutoff as a screen coverage target (no new packed bits).
    // BLEND/optical materials keep their original ordering and outputs.
    float stippleCoverage = alphaCoverageRaw>0.0 ? alphaCoverage : alphaCutoff;
    if(stippleCoverage>0.001 && stippleCoverage<0.999){
      uvec2 pixel=uvec2(gl_FragCoord.xy)&uvec2(3u);
      uint rank=((pixel.x&1u)<<1u)|((pixel.x^pixel.y)&1u)|
                ((pixel.x&2u)<<1u)|((pixel.y&2u)<<2u);
      if(rawAlpha*stippleCoverage*16.0<=float(rank)){ discard; }
    }
#endif
    baseAlpha = 1.0 ;
  } else if(alphaMode == 2u){
    if(alphaCoverage < 0.999){ baseAlpha = 1.0 ; }
    if(baseAlpha <= 0.001){ discard ; }
  }
  bool gltfCullMaterial = (pc.normalTexIndex & 0x80000u) != 0u ;
  bool doubleSidedMaterial = (pc.normalTexIndex & 0x40000u) != 0u ;
  bool mirroredFacing = (pc.normalTexIndex & 0x20000u) != 0u ;
  bool backFace = mirroredFacing ? false : !gl_FrontFacing ;
  if(gltfCullMaterial && !doubleSidedMaterial && !gl_FrontFacing){ discard ; }

  int geometryPass = (pc.isMask >> 8) & 7 ;
#ifdef NY_VK_DEPTH_PEEL
  bool scenePeel=geometryPass==0 && (uint(pc.isMask)&0x20000000u)!=0u;
  if(scenePeel){
    // The prior layer's exact D32 value is copied into R32_SFLOAT. Strict
    // comparison also rejects pixels where the previous layer had no hit
    // (far clear), and works for perspective AND orthographic projections.
    uint slot=(uint(pc.isMask)>>16u)&0x7ffu;
    if(slot!=0u){
      float previous=texelFetch(texSamplers[nonuniformEXT(slot-1u)],ivec2(gl_FragCoord.xy),0).r;
#ifdef NY_VK_REVERSE_Z
      if(gl_FragCoord.z>=previous){discard;}
#else
      if(gl_FragCoord.z<=previous){discard;}
#endif
    }
  }
  if(geometryPass==0 && (uint(pc.isMask)&0x40000000u)!=0u){
    // The first pass captured nearest clip-W/(1+clip-W) in packed RG.
    // After depth is cleared, reject that first layer and display the
    // closest strictly deeper layer. No dependency on D32 reversal.
    int frontDepth=int(-scene.targets.y)-1;
    if(scene.targets.y < -0.5 && frontDepth>=0 && frontDepth<1024){
      ivec2 extent=textureSize(texSamplers[nonuniformEXT(uint(frontDepth))],0);
      ivec2 pixel=ivec2(gl_FragCoord.xy);
      if(all(greaterThanEqual(pixel,ivec2(0))) && all(lessThan(pixel,extent))){
        float nearest=viewDepthEncoded(frontDepth,pixel,extent);
        float current=1.0/(1.0+gl_FragCoord.w);
        if(nearest<0.99999 && current<=nearest+3.0/65535.0){ discard; }
      }
    }
  }
#endif
  if(geometryPass==4){
    if(alphaMode==2u || unpackByte(pc.bsdf0Packed,16u)>0.0){discard;}
    uint owner=(uint(pc.isMask)>>16u)&255u;
    if(owner==0u){discard;}
    float z=gl_FragCoord.z;
#ifdef NY_VK_REVERSE_Z
    z=1.0-z;
#endif
    uint d=uint(clamp(z,0.0,1.0)*65535.0+0.5);
    vec3 n=getNormal();
    if(doubleSidedMaterial&&backFace){n=-n;}
    n/=abs(n.x)+abs(n.y)+abs(n.z);
    vec2 oct=n.xy;
    if(n.z<0.0){oct=(1.0-abs(oct.yx))*mix(vec2(-1),vec2(1),greaterThanEqual(oct,vec2(0)));}
    uvec2 q=uvec2(round(clamp(oct*0.5+0.5,0.0,1.0)*15.0));
    outColor=vec4(d>>8u,d&255u,(q.x<<4u)|q.y,owner)/255.0;
    return;
  }
  if((geometryPass==3 || geometryPass>=5) && (alphaMode==2u || unpackByte(pc.bsdf0Packed,16u)>0.0)){discard;}
  if(geometryPass==6){
    bool perspective=any(notEqual(vec3(pc.vp[0].w,pc.vp[1].w,pc.vp[2].w),vec3(0)));
    outColor=lpPackWord(floatBitsToUint(perspective?gl_FragCoord.w:gl_FragCoord.z));
    return;
  }
  if(geometryPass==1 || geometryPass==2){
    if(alphaMode == 2u || unpackByte(pc.bsdf0Packed,16u)>0.0){discard;}
    float z = geometryPass==1 ? gl_FragCoord.z : 1.0/(1.0+gl_FragCoord.w) ;
#ifdef NY_VK_REVERSE_Z
    // Sun shadow geometry textures use the canonical near=0,far=1 packed
    // encoding even while the hardware D32 attachment is reverse mapped.
    if(geometryPass==1){z=1.0-z;}
#endif
    float energy = max3(unpackEmissive(pc.emissivePacked)) ;
    // Rim emission (alpha bit 2) lights only the silhouette and is not a
    // light source: kept out of the bloom capture, which is not redrawn
    // while the static world image is reused, so it left a glowing smudge
    // where the player stood when the wings went on.
    if((pc.alphaPacked & 4u) != 0u){ energy = 0.0 ; }
    // Shared draw pipelines may blend. Keep alpha opaque in both data passes.
    uint d = uint(clamp(z,0.0,1.0)*65535.0+0.5) ;
    vec3 packed = vec3(vec2(d>>8u,d&255u)/255.0,clamp((energy-1.0)*0.5,0.0,1.0)) ;
    outColor = vec4(geometryPass==1 ? packDepth(z) : packed,1.0) ;
    return ;
  }
#ifdef NY_LIT_FLAT
  // Interface pipelines only draw flat colour. Leaving the lighting out
  // keeps their shader small enough to compile before the first frame.
  {
#else
  if(pc.isUnlit != 0 && !solidMaterial){
#endif
    if(geometryPass==5){outColor=vec4(0.0);return;}
#if !defined(NY_LIT_FAST) && !defined(NY_LIT_FLAT) && !defined(NY_SMALL_RASTER_SHADE)
    if(vertexColorPrimary && (pc.alphaPacked & 0xffffu)==0xef02u && geometryPass==0){
      outColor=effectColor(baseTint) ;
      if(outColor.a<0.002){ discard ; }
      return ;
    }
#endif
#ifdef NY_GL
    if(geometryPass==0 && (pc.baseTexIndex&0x00200000u)!=0u){
      outColor=vec4(blockLight(baseTint.rgb),1.);
      return;
    }
#endif
    vec3 unlitRgb = vertexCoverageMask ? baseTint.rgb : tex.rgb * baseTint.rgb ;
    if(geometryPass==3){outColor=vec4(unlitRgb/(1.0+unlitRgb),1.0);return;}
    vec3 baseRgb = (vertexColorPrimary || vertexCoverageMask || baseTextureLinear) ? unlitRgb : linearToSrgb(unlitRgb) ;
    if((pc.baseTexIndex & 0x00400000u)!=0u && scene.targets.x>0.5){
      // Preserve the baked diffuse bounce and attenuate the prelit color
      // only where the current dynamic orthographic map detects occlusion.
      float visibility=sunVisibility(getNormal(),normalize(scene.sun.xyz));
      baseRgb*=mix(0.55,1.0,visibility);
    }
    // UI draws (images, icons, glyphs) go through this path with alpha mode
    // 0 and rely on texture alpha for blending; opaque glTF unlit materials
    // use opaque pipelines, where the written alpha is not blended.
    #ifdef NY_VK_DEPTH_PEEL
    if(scenePeel){outColor=vec4(baseRgb,baseAlpha);return;}
#endif
    outColor = vec4(baseRgb, alphaMode == 0u ? clamp(rawAlpha, 0.0, 1.0) : baseAlpha) ;
    return ;
  }
#ifndef NY_LIT_FLAT

  vec3 baseColor = vertexColorPrimary ? baseTint.rgb : (vertexCoverageMask ? baseTint.rgb : tex.rgb * baseTint.rgb) ;
  // Hair reserves 41..42 within solid kind 5. Its UVs follow the
  // simulated guides, so the grain travels with the lock during combing.
  bool hairLock=solidMaterial && vUV.x>=40.99 && vUV.x<=42.01;
  vec2 solidDetail=vec2(1.0,0.0);
  if(solidMaterial){
    if(hairLock){
      float strand=(vUV.x-41.0)*262.0;
      strand+=0.12*sin(vUV.y*16.0+strand*0.17);
      float fade=1.0-smoothstep(0.18,0.74,fwidth(strand));
      float grain=fade*(0.16*sin(strand*6.2831853)+0.09*sin(strand*3.897));
      solidDetail=vec2(1.0+grain,0.0);
    }else solidDetail=solidSurfaceDetail(solidKind);
    // Solid tints historically describe display colours. Decode them once
    // before applying the same lamps, environment and display transform as
    // the rest of the world; metalness remains independent of roughness.
    baseColor=srgbToLinear(baseTint.rgb)*solidDetail.x;
  }

  // ------------------------------------------------------------ normals
  vec3 N = getNormal() ;
  if(backFace && !solidMaterial){ N = -N ; }
  vec3 V = normalize(surfaceToEye(vWorldPos)) ;
  if(solidMaterial && dot(N,V)<0.0){ N=-N; }
  vec3 Ngeom = N ;
  float normalScale = decodeNormalScale7(pc.normalTexIndex) ;
#ifndef NY_LIT_FAST
  bool clearcoatOnlyNormal = (pc.normalTexIndex & 0x80000000u) != 0u ;
  vec3 mappedNormal = applyNormalMap(N, backFace, pc.normalTexIndex, pc.normalUvXf0, pc.normalUvXf1, normalScale) ;
  // Without clearcoatNormalTexture the coat follows the geometric normal.
  vec3 coatNormal = clearcoatOnlyNormal ? mappedNormal : Ngeom ;
  if(!clearcoatOnlyNormal){ N = mappedNormal ; }
#endif
  // Specular anti-aliasing (Tokuyoshi & Kaplanyan): widen alpha by the
  // screen-space variance of the shading normal.
  vec3 dndx = dFdx(N) ;
  vec3 dndy = dFdy(N) ;
  float kernelAlpha2 = min(0.5 * (dot(dndx, dndx) + dot(dndy, dndy)), 0.18) ;

  // ------------------------------------------------------------ material
  float metallic = vertexPackedMaterial ? vColor.r : unpackByte(pc.material, 0u) ;
  float roughness = vertexPackedMaterial ? vColor.g : unpackByte(pc.material, 8u) ;
  uint mrPacked = vertexPackedMaterial ? 0u : (pc.material >> 16u) ;
  uint mrWord = mrPacked & 0x7FFFu ;
  vec3 specularColor = unpackRgb8(pc.bsdf1Packed) ;
  float ior = 1.0 + unpackByte(pc.bsdf1Packed, 24u) * 1.5 ;
  float specularFactor = unpackByte(pc.bsdf0Packed, 0u) ;
  if(solidMaterial){
    bool metal=solidKind>5.5 && solidKind<6.5,rubber=solidKind>6.5;
    metallic=metal ? 1.0 : 0.0;
    roughness=hairLock ? mix(0.34,0.51,vUV.y) : clamp(vUV.y+solidDetail.y,rubber ? .78 : metal ? .20 : .32,1.0);
    mrPacked=0u; mrWord=0u;
    ior=rubber ? 1.46 : 1.50;
    specularColor=vec3(1.0); specularFactor=1.0;
  }
  if(!vertexPackedMaterial && mrWord == 0u && (pc.mrUvXf1 & 0x80000000u) != 0u){
    roughness *= unpackByte(pc.mrUvXf0,8u);
    metallic *= unpackByte(pc.mrUvXf0,16u);
  }
#ifndef NY_LIT_FAST
  if(mrWord != 0u && (mrWord - 1u) < 1024u){
    vec2 mrUV = applyUvXf(((mrPacked & 0x8000u) != 0u) ? vUV2 : vUV, pc.mrUvXf0, pc.mrUvXf1) ;
    vec4 mrTex = texture(texSamplers[nonuniformEXT(mrWord - 1u)], mrUV) ;
    if(specGlossWorkflow){
      // KHR_materials_pbrSpecularGlossiness: specular RGB (sRGB), gloss in A.
      roughness = 1.0 - (1.0 - roughness) * mrTex.a ;
      specularColor *= srgbToLinear(mrTex.rgb) ;
    } else {
      roughness *= mrTex.g ;
      metallic *= mrTex.b ;
    }
  }
#endif
  metallic = sat1(metallic) ;
  roughness = sat1(roughness) ;

  float sheenRoughness = unpackByte(pc.bsdf0Packed, 8u) ;
  float transmission = unpackByte(pc.bsdf0Packed, 16u) ;
  float iridescence = unpackByte(pc.bsdf0Packed, 24u) ;
  vec3 sheenColor = unpackRgb8(pc.bsdf2Packed) ;
  float thickness = unpackByte(pc.bsdf2Packed, 24u) * 4.0 ;   // authored world units
  vec3 attenuationColor = unpackRgb8(pc.bsdf3Packed) ;
  uint bsdf3A = (pc.bsdf3Packed >> 24u) & 255u ;
  bool packedIriParams = iridescence > 0.0 && !extSpecularHDR && bsdf3A == 254u ;
  // 255 = infinite attenuation distance, 1..253 = (0, 10] world units.
  float attenuationDistance = (bsdf3A >= 254u || extSpecularHDR) ? 0.0 : float(bsdf3A) * (10.0 / 253.0) ;
  if(extSpecularHDR){ specularColor *= mix(1.0, 25.0, float(bsdf3A) / 255.0) ; }
  if(packedIriParams || extSpecularHDR){ attenuationColor = vec3(1.0) ; }
  float iridescenceIor = 1.3 ;
  float iriThicknessMin = packedIriParams ? unpackByte(pc.bsdf3Packed, 8u) * 800.0 : 100.0 ;
  float iriThicknessMax = packedIriParams ? unpackByte(pc.bsdf3Packed, 16u) * 800.0 : 400.0 ;
  if(packedIriParams){
    iridescenceIor = mix(1.0, 3.0, unpackByte(pc.bsdf3Packed, 0u)) ;
  }
  float iriThicknessT = 1.0 ;
  float clearcoat = unpackByte(pc.bsdf4Packed, 0u) ;
  float clearcoatRoughness = unpackByte(pc.bsdf4Packed, 8u) ;
  float anisotropyStrength = unpackByte(pc.bsdf4Packed, 16u) ;
  float dispersion = unpackByte(pc.bsdf4Packed, 24u) * 10.0 ;
  float diffuseTransmission = unpackByte(pc.bsdf5Packed, 0u) ;
  float subsurfaceFactor = unpackByte(pc.bsdf5Packed, 16u) ;
  vec3 diffuseTransmissionColor = extDiffuseTransmissionColor ? sheenColor : vec3(1.0) ;
  if(extDiffuseTransmissionColor){ sheenColor = vec3(0.0) ; }

  vec2 anisotropyDir = vec2(1.0, 0.0) ;
  vec2 emissiveUV = mapUv(pc.emissiveTexIndex, pc.emissiveUvXf0, pc.emissiveUvXf1) ;
  uint emissiveIndex = pc.emissiveTexIndex ;
  bool extTransmissionMap = (emissiveIndex & 0x20000u) != 0u ;
  bool extDiffuseTransmissionMap = (emissiveIndex & 0x40000u) != 0u ;
  emissiveIndex = ((emissiveIndex & 0x80000000u) != 0u) ? 0xFFFFFFFFu : (emissiveIndex & 0xFFFFu) ;
  uint occIndex = pc.occlusionTexIndex & 0xFFFFu ;
  bool hasOccTexture = (pc.occlusionTexIndex & 0x80000000u) == 0u && occIndex < 1024u ;
  bool occSlotIsAo = !extSpecularMap && !extSheenColorMap && !extClearcoatMap && !extThicknessMap && !extIridescenceMap ;
  float ao = 1.0 ;
  if(!hasOccTexture && occSlotIsAo && (pc.occlusionUvXf1 & 0x80000000u) != 0u){
    ao = mix(1.0,unpackByte(pc.occlusionUvXf0,0u),occStrength);
  }
#ifndef NY_LIT_FAST
  // Extension textures that share the occlusion / emissive / ext2 slots.
  if(hasOccTexture){
    vec4 occTex = texture(texSamplers[nonuniformEXT(occIndex)], mapUv(pc.occlusionTexIndex, pc.occlusionUvXf0, pc.occlusionUvXf1)) ;
    if(occSlotIsAo){ ao = mix(1.0, occTex.r, occStrength) ; }
    else if(extSpecularMap){ specularFactor *= occTex.a ; }
    else if(extSheenColorMap){ sheenColor *= occTex.rgb ; }
    else if(extClearcoatMap){ clearcoat *= occTex.r ; }
    else if(extThicknessMap){ thickness *= occTex.g ; }
    else if(extIridescenceMap){ iridescence *= occTex.r ; }
  }
  uint ext2Word = pc.mrTexIndex ;
  if((ext2Word & 0x80000000u) == 0u){
    uint ext2Index = ext2Word & 0xFFFFu ;
    uint ext2Type = (ext2Word >> 24u) & 0x0Fu ;
    vec2 ext2UV = applyUvXf(((ext2Word & 0x10000u) != 0u) ? vUV2 : vUV, pc.mrUvXf0, pc.mrUvXf1) ;
    float anisotropyRotation = decodeAnisoRot7((ext2Word >> 17u) & 127u) ;
    vec2 rot = vec2(cos(anisotropyRotation), sin(anisotropyRotation)) ;
    if(ext2Type == 4u){ anisotropyDir = rot ; }
    if(ext2Index < 1024u){
      vec4 ext2Tex = texture(texSamplers[nonuniformEXT(ext2Index)], ext2UV) ;
      if(ext2Type == 1u){ transmission *= ext2Tex.r ; }
      else if(ext2Type == 2u){ sheenRoughness *= ext2Tex.a ; }
      else if(ext2Type == 3u){ iriThicknessT = ext2Tex.g ; }
      else if(ext2Type == 4u){
        anisotropyStrength *= ext2Tex.b ;
        vec2 dir = ext2Tex.rg * 2.0 - 1.0 ;
        if(dot(dir, dir) > 1e-8){
          dir = normalize(dir) ;
          anisotropyDir = vec2(dir.x * rot.x - dir.y * rot.y, dir.x * rot.y + dir.y * rot.x) ;
        }
      }
      else if(ext2Type == 5u){ clearcoatRoughness *= ext2Tex.g ; }
      else if(ext2Type == 7u){ if(!extThicknessMap){ thickness *= ext2Tex.g ; } }
      else if(ext2Type == 6u){
        diffuseTransmission *= ext2Tex.a ;
        if(!extDiffuseTransmissionColor){ diffuseTransmissionColor = ext2Tex.rgb ; }
      }
    }
  }
  if(emissiveIndex < 1024u && (extTransmissionMap || extDiffuseTransmissionMap || extDiffuseTransmissionColor || extSpecularColorMap)){
    vec4 eTex = texture(texSamplers[nonuniformEXT(emissiveIndex)], emissiveUV) ;
    if(extTransmissionMap){ transmission *= eTex.r ; }
    if(extDiffuseTransmissionMap){ diffuseTransmission *= eTex.a ; }
    else if(extDiffuseTransmissionColor){ diffuseTransmissionColor *= eTex.rgb ; }
    if(extSpecularColorMap && !specGlossWorkflow){ specularColor *= eTex.rgb ; }
  }
  // KHR_materials_subsurface / translucency carry no separate pass here; their
  // factor drives the diffuse-transmission lobe (colour set by scene.ny).
  diffuseTransmission = max(diffuseTransmission, subsurfaceFactor) ;
#else
  if(hasOccTexture && occSlotIsAo){
    ao = mix(1.0, texture(texSamplers[nonuniformEXT(occIndex)], mapUv(pc.occlusionTexIndex, pc.occlusionUvXf0, pc.occlusionUvXf1)).r, occStrength) ;
  }
#endif
  transmission = sat1(transmission) ;
  diffuseTransmission = sat1(diffuseTransmission) ;

  // ------------------------------------------------------------ surface
  Surface s ;
  s.N = N ;
  s.V = V ;
  s.NoV = max(dot(N, V), 1e-4) ;
  float alpha2 = alphaOf(roughness) ;
  alpha2 = alpha2 * alpha2 ;
  s.alpha = max(sqrt(min(alpha2 + kernelAlpha2, 1.0)), MIN_ALPHA) ;
  float effRoughness = sqrt(s.alpha) ;
  s.metallic = metallic ;
  s.specularWeight = 1.0 ;
  if(specGlossWorkflow){
    // Specular-glossiness: diffuse keeps (1 - max(specular)) of its energy.
    vec3 f0 = clamp(specularColor, vec3(0.0), vec3(1.0)) ;
    s.F0 = f0 ;
    s.F90 = vec3(1.0) ;
    s.dielectricF0 = f0 ;
    s.dielectricF90 = 1.0 ;
    s.diffuseColor = baseColor * (1.0 - max3(f0)) ;
    s.specularWeight = 0.0 ;
    s.metallic = 0.0 ;
  } else {
    float f0Ior = (ior - 1.0) / (ior + 1.0) ;
    vec3 dielectricF0 = min(vec3(f0Ior * f0Ior) * specularColor, vec3(1.0)) ;
    s.dielectricF0 = dielectricF0 * specularFactor ;
    s.dielectricF90 = specularFactor ;
    s.F0 = mix(s.dielectricF0, baseColor, metallic) ;
    s.F90 = mix(vec3(s.dielectricF90), vec3(1.0), metallic) ;
    s.diffuseColor = baseColor * (1.0 - metallic) ;
  }
  vec2 ab = envBrdf(effRoughness, s.NoV) ;
  // Energy lost to single scattering is returned in the F0 colour
  // (Fdez-Aguera / Filament), so rough metals do not darken.
  s.energyComp = vec3(1.0) + s.F0 * (1.0 / max(ab.x + ab.y, 1e-3) - 1.0) ;
  s.transmission = transmission ;
  s.diffuseTransmission = diffuseTransmission ;
  s.diffuseTransmissionColor = diffuseTransmissionColor ;
  s.volumeTransmittance = vec3(1.0) ;
  s.iridescence = 0.0 ;
  s.iridescenceF = vec3(0.0) ;
  s.clearcoat = 0.0 ;
  s.coatN = Ngeom ;
  s.coatAlpha = 1.0 ;
  s.sheenColor = vec3(0.0) ;
  s.sheenRoughness = 1.0 ;
  s.sheenScale = 1.0 ;
  s.anisotropy = 0.0 ;
  s.anisoT = vec3(1.0, 0.0, 0.0) ;
  s.anisoB = vec3(0.0, 1.0, 0.0) ;
  vec3 R = reflect(-V, N) ;
#ifndef NY_LIT_FAST
  if(thickness > 0.0 && attenuationDistance > 0.0){
    // Beer-Lambert. gltf/mesh.ny pre-scales thickness by the node's world
    // scale, so both lengths are in authored world units.
    s.volumeTransmittance = pow(max(attenuationColor, vec3(1e-4)), vec3(thickness / attenuationDistance)) ;
  }
  float iriThicknessNm = mix(iriThicknessMin, iriThicknessMax, sat1(iriThicknessT)) ;
  if(iridescence > 0.0 && iriThicknessNm > 0.0){
    s.iridescence = sat1(iridescence) ;
    vec3 iriDielectric = evalIridescence(iridescenceIor, s.NoV, iriThicknessNm, s.dielectricF0) ;
    vec3 iriMetal = evalIridescence(iridescenceIor, s.NoV, iriThicknessNm, baseColor) ;
    s.iridescenceF = mix(iriDielectric, iriMetal, metallic) ;
  }
  if(clearcoat > 0.0){
    s.clearcoat = sat1(clearcoat) ;
    s.coatN = coatNormal ;
    float ca = alphaOf(sat1(clearcoatRoughness)) ;
    vec3 cdx = dFdx(coatNormal) ;
    vec3 cdy = dFdy(coatNormal) ;
    s.coatAlpha = max(sqrt(min(ca * ca + min(0.5 * (dot(cdx, cdx) + dot(cdy, cdy)), 0.18), 1.0)), MIN_ALPHA) ;
  }
  if(max3(sheenColor) > 0.0){
    s.sheenColor = sheenColor ;
    s.sheenRoughness = max(sheenRoughness, 0.01) ;
    s.sheenScale = 1.0 - max3(sheenColor) * sheenAlbedo(s.NoV, s.sheenRoughness) ;
  }
  if(hairLock){
    anisotropyStrength=0.78;
    anisotropyDir=vec2(0.0,1.0);
  }
  if(anisotropyStrength > 0.0){
    vec3 T ;
    vec3 B ;
    if(!hairLock && dot(vTangent.xyz, vTangent.xyz) > 1e-10){
      T = normalize(vTangent.xyz - N * dot(N, vTangent.xyz)) ;
      B = cross(N, T) * (vTangent.w < 0.0 ? -1.0 : 1.0) ;
    } else {
      vec2 duv1 = dFdx(hairLock ? vUV : baseUV) ;
      vec2 duv2 = dFdy(hairLock ? vUV : baseUV) ;
      float det = duv1.x * duv2.y - duv1.y * duv2.x ;
      vec3 t = (dFdx(vWorldPos) * duv2.y - dFdy(vWorldPos) * duv1.y) * (det < 0.0 ? -1.0 : 1.0) ;
      t -= N * dot(N, t) ;
      T = dot(t, t) > 1e-20 ? normalize(t) : normalize(abs(N.y) < 0.999 ? cross(vec3(0.0, 1.0, 0.0), N) : vec3(1.0, 0.0, 0.0)) ;
      B = cross(N, T) ;
    }
    s.anisotropy = sat1(anisotropyStrength) ;
    s.anisoT = normalize(T * anisotropyDir.x + B * anisotropyDir.y) ;
    s.anisoB = normalize(cross(N, s.anisoT)) ;
    // Bent reflection vector for the anisotropic IBL lookup.
    vec3 anisoTangentV = cross(s.anisoB, V) ;
    vec3 anisoNormal = cross(anisoTangentV, s.anisoB) ;
    float bend = 1.0 - s.anisotropy * (1.0 - roughness) ;
    bend *= bend ;
    bend *= bend ;
    R = reflect(-V, normalize(mix(anisoNormal, N, bend))) ;
  }
#endif

  // The light prepass factors only the isotropic opaque BRDF. Its compact
  // G-buffer deliberately rejects very smooth or poorly representable
  // surfaces; all material extensions continue through full PBR.
  bool lpEligible=alphaMode!=2u && s.transmission==0.0 && s.diffuseTransmission==0.0 &&
      s.clearcoat==0.0 && s.iridescence==0.0 && s.anisotropy==0.0 &&
      max3(s.sheenColor)==0.0 && effRoughness>=0.25;
  uint lpWord=0u;
  if(lpEligible && (geometryPass==5 || scene.lightPrepass.x!=0u)){
    lpWord=lpSurfaceWord(s.N,effRoughness);
    lpEligible=abs(lpRoughness(lpWord)-effRoughness)<0.00015 &&
        dot(lpNormal(lpWord),s.N)>0.999999;
  }
  if(geometryPass==5){
    outColor=lpEligible?lpPackWord(lpWord):vec4(0.0);
    return;
  }

  // ------------------------------------------------------------ punctual
  vec3 Lo = vec3(0.0) ;
  int debugView = geometryPass==0 ? int(scene.params.w) : 0 ;
  if(debugView==11){
    outColor=vec4(gl_FrontFacing ? vec3(.12,.86,.72) : vec3(1.,.32,.19),1.);
    return;
  }
  if(debugView==9){
    vec3 L=scene.sun.xyz;
    if(dot(L,L)<1e-8) L=-scene.lightDirOuter[0].xyz;
    if(dot(L,L)<1e-8) L=DEFAULT_KEY_DIR;
    outColor=vec4(vec3(sunVisibility(Ngeom,normalize(L))),1.);
    return;
  }
  if(debugView==10 && s.transmission<=0.){outColor=vec4(.02,.025,.04,1.);return;}
  if(debugView==1){outColor=vec4(N*0.5+0.5,1.0);return;}
  if(debugView==2){outColor=vec4(0.0,roughness,metallic,1.0);return;}
  vec4 screen = geometryPass==0 ? screenLight(Ngeom,V,true) : vec4(0,0,0,1);
  ao *= screen.a;
  if(debugView==4){
    vec3 bounce=max(vec3(0.),screen.rgb+sampleVoxelIrradiance(vWorldPos)+sampleGibsIrradiance(Ngeom));
    outColor=vec4(linearToSrgb(bounce/(1.+bounce)),1.);
    return;
  }
  if(debugView==3){outColor=vec4(vec3(ao),1.0);return;}
  bool customSun = scene.sun.w >= 0.0 && dot(scene.sun.xyz,scene.sun.xyz)>0.5 ;
  bool lpUsed=false;
  if(geometryPass==0 && lpEligible && !customSun && scene.targets.x<=0.5 &&
     scene.shadowAtlas.x<=0.5 && (scene.forwardInfo.w&2u)==0u &&
     all(greaterThan(scene.lightPrepass.xyz,uvec3(0u))) &&
     all(equal(NY_CAM_POS,scene.lightPrepassCamera.xyz)) && pc.vp==scene.lightPrepassVP){
    uint normalSlot=scene.lightPrepass.y-1u, depthSlot=scene.lightPrepass.z-1u;
    uint lightSlot=scene.lightPrepass.x-1u;
    ivec2 pixel=ivec2(gl_FragCoord.xy);
    ivec2 extent=textureSize(texSamplers[nonuniformEXT(normalSlot)],0);
    bool perspective=any(notEqual(vec3(pc.vp[0].w,pc.vp[1].w,pc.vp[2].w),vec3(0)));
    if(all(greaterThanEqual(pixel,ivec2(0))) && all(lessThan(pixel,extent)) &&
       lpUnpackWord(texelFetch(texSamplers[nonuniformEXT(normalSlot)],pixel,0))==lpWord &&
       lpUnpackWord(texelFetch(texSamplers[nonuniformEXT(depthSlot)],pixel,0))==
          floatBitsToUint(perspective?gl_FragCoord.w:gl_FragCoord.z)){
      vec4 a=texelFetch(texSamplers[nonuniformEXT(lightSlot)],pixel,0);
      if(a.x>=0.0){
        vec4 b=texelFetch(texSamplers[nonuniformEXT(lightSlot)],pixel+ivec2(0,extent.y),0);
        vec4 c=texelFetch(texSamplers[nonuniformEXT(lightSlot)],pixel+ivec2(0,2*extent.y),0);
        vec3 A=a.xyz,B=vec3(a.w,b.xy),C=vec3(b.zw,c.x),D=c.yzw;
        Lo=(s.diffuseColor/PI)*((vec3(1.0)-s.dielectricF0*s.specularWeight)*A+
            (1.0-s.dielectricF90*s.specularWeight)*B)+
            s.energyComp*(s.F0*C+s.F90*D);
        lpUsed=true;
      }
    }
  }
  if(geometryPass==0 && scene.lightPrepass.w!=0u){
    outColor=lpUsed?vec4(0,1,0,1):vec4(1,0,1,1);
    return;
  }
  // The sun as the ambient bounce below sees it.
  vec3 bounceCol = vec3(0.0), bounceDir = vec3(0.0,1.0,0.0) ;
  if(!lpUsed){
  bool anyLight = customSun ;
  if(customSun){
    vec3 L = normalize(scene.sun.xyz) ;
    bounceCol = scene.sunColor.rgb*scene.sun.w ; bounceDir = L ;
    Lo += evalPunctual(s,L,scene.sunColor.rgb*scene.sun.w)*sunRim(sunVisibility(Ngeom,L)) ;
  }
#ifndef NY_FAST_ENV_ONLY
  uint forwardMode = scene.forwardInfo.y ;
  bool clustered = forwardMode == 1u ;
  int lightCount = forwardMode == 0u ? 8 : int(scene.forwardInfo.x) ;
  uvec4 lightMask = uvec4(0u) ;
  int maskWord = 0 ;
  if(clustered){
    lightMask = scene.forwardGlobal ;
    if((scene.forwardInfo.w & 1u) != 0u &&
       all(greaterThanEqual(vWorldPos,scene.forwardMin.xyz)) &&
       all(lessThanEqual(vWorldPos,scene.forwardMax.xyz))){
      vec3 local = (vWorldPos-scene.forwardMin.xyz)/(scene.forwardMax.xyz-scene.forwardMin.xyz) ;
      ivec3 cell = clamp(ivec3(local*8.0),ivec3(0),ivec3(7)) ;
      lightMask |= scene.forwardCells[cell.x+8*(cell.y+8*cell.z)] ;
    }
    // A nonzero light elsewhere in the scene must still suppress the default key.
    anyLight = anyLight || scene.forwardInfo.z != 0u ;
  }
  // Diagnostic reports actual GPU shader loop candidates, before attenuation.
  if((scene.forwardInfo.w & 2u) != 0u && geometryPass == 0){
    ivec4 counts = bitCount(lightMask) ;
    int candidates = clustered ? counts.x+counts.y+counts.z+counts.w : lightCount ;
    outColor = vec4(float(candidates)/128.0,0.0,1.0,1.0) ;
    return ;
  }
  for(int iteration = 0 ; iteration < lightCount ; iteration++){
    int li = iteration ;
    if(clustered){
      while(maskWord < 4 && lightMask[maskWord] == 0u){maskWord++;}
      if(maskWord == 4){break;}
      li = 32*maskWord + findLSB(lightMask[maskWord]) ;
      lightMask[maskWord] &= lightMask[maskWord]-1u ;
    }
    vec4 lPosType, lColRange, lDirOuter ;
    if(li < 8){
      lPosType = scene.lightPosType[li] ;
      lColRange = scene.lightColorRange[li] ;
      lDirOuter = scene.lightDirOuter[li] ;
    }else{
      int extra = 3*(li-8) ;
      lPosType = scene.forwardExtra[extra] ;
      lColRange = scene.forwardExtra[extra+1] ;
      lDirOuter = scene.forwardExtra[extra+2] ;
    }
    if(dot(lColRange.rgb, lColRange.rgb) < 1e-8){ continue ; }
    anyLight = true ;
    float lType = lPosType.w ;
    vec3 L ;
    float atten = 1.0 ;
    if(lType < 0.5){
      if(customSun){continue;}
      L = normalize(-lDirOuter.xyz) ;
      if(li==0){atten *= sunVisibility(Ngeom,L); bounceCol = lColRange.rgb ; bounceDir = L ;}
    } else {
      vec3 toLight = lPosType.xyz - vWorldPos ;
      float dist2 = max(dot(toLight, toLight), 1e-8) ;
      L = toLight * inversesqrt(dist2) ;
      atten = 1.0 / dist2 ;
      float range = lColRange.w ;
      if(range > 0.0){
        // KHR_lights_punctual recommended smooth range window.
        float r = dist2 / (range * range) ;
        atten *= sat1(1.0 - r * r) ;
      }
      if(lType > 1.5){
        float outerCos = lDirOuter.w ;
        float innerCos = min(outerCos + 0.1, 1.0) ;
        float t = sat1((dot(-L, normalize(lDirOuter.xyz)) - outerCos) / max(innerCos - outerCos, 1e-4)) ;
        atten *= t * t ;
      }
    }
    Lo += evalPunctual(s, L, lColRange.rgb * atten) ;
  }
#endif
  if(!anyLight){
    Lo += evalPunctual(s, normalize(DEFAULT_KEY_DIR), DEFAULT_KEY_COLOR) * sunVisibility(Ngeom,normalize(DEFAULT_KEY_DIR)) ;
  }
  }

  // ------------------------------------------------------------ image based
  vec3 irradiance = sampleEnvDiffuse(N) ;
  // Approximate the missing lower hemisphere on an overcast ground plane.
  if(scene.sunColor.w>0.5){irradiance *= 0.76 + 0.24*N.y;}
  else if(dot(bounceCol,bounceCol)>0.0){
    // One cheap bounce: sunlit ground lights faces that turn away from the
    // sky, and the sky fill is pulled toward a warm neutral, so shade reads
    // as shade instead of navy.
    float lum = dot(irradiance, vec3(0.2126,0.7152,0.0722));
    irradiance = mix(irradiance, vec3(lum)*vec3(1.08,1.0,0.88), 0.55);
    irradiance += bounceCol*max(bounceDir.y,0.0)*vec3(0.40,0.35,0.27)
                  *(0.45*(0.5-0.5*N.y)+0.13)*0.3183;
  }
  // Buried halls: no sun bounce, but the lamp-lit pale floor lights what
  // faces down (beam and shelf undersides, soffits), so they read as shade
  // instead of black. Scaled by the missing sky so open ground is unchanged.
  float burial = 1.0-envFill() ;
  if(scene.sunColor.w<-0.5 && burial>0.0){
    irradiance += vec3(0.34,0.31,0.26)*burial*(0.5-0.5*N.y)*0.3183 ;
  }
  vec3 FssEss = s.F0 * ab.x + s.F90 * ab.y ;
  vec3 FdEss = s.dielectricF0 * ab.x + vec3(s.dielectricF90) * ab.y ;
#ifndef NY_LIT_FAST
  if(s.iridescence > 0.0){
    FssEss = mix(FssEss, s.iridescenceF * ab.x + vec3(ab.y), s.iridescence) ;
    FdEss = mix(FdEss, s.iridescenceF * ab.x + vec3(ab.y), s.iridescence) ;
  }
#endif
  // Ambient occlusion scales indirect (environment) light only; transmitted
  // scene radiance below is a direct view of the background.
  vec3 incoming = sampleEnvSpec(R,effRoughness) ;
  if(scene.sunColor.w>0.5){incoming *= 1.0 - 0.38*smoothstep(0.0,0.35,-R.y);}
  if(geometryPass==0 && (scene.probes.z>0.5 || scene.voxelAtlas.w>0.5) && max3(FssEss)>0.04 && effRoughness<0.44){
    vec3 voxelRay = scene.voxelAtlas.w>0.5 ? projectedReflection(vWorldPos,N,R) : R;
    vec4 traced = traceVoxelReflection(vWorldPos,voxelRay,N);
    if(traced.a>0.0){
      incoming = mix(incoming,traced.rgb,traced.a*(1.0-smoothstep(0.18,0.44,effRoughness)));
    }
    // A selected static subset deliberately excludes animated, masked and
    // optical geometry. Visible raster depth/color is authoritative in this
    // mixed case; SSR blends over the captured static radiance where valid.
    if(scene.probes.z>0.5 && (traced.a<=0.0 || scene.voxelAtlas.z<0.0)){
      incoming = reflectScene(R,effRoughness,incoming);
    }
  }
  vec3 specIbl = incoming * FssEss * s.energyComp * ao ;
  vec3 bakedIndirect = geometryPass==0 ? sampleVoxelIrradiance(vWorldPos) : vec3(0.0) ;
  vec3 surfelIndirect = geometryPass==0 ? sampleGibsIrradiance(Ngeom) : vec3(0.0);
  vec3 diffuseBrdf = (irradiance * ao + screen.rgb + bakedIndirect + surfelIndirect) * s.diffuseColor ;
  vec3 base = diffuseBrdf ;
#ifndef NY_LIT_FAST
  if(s.diffuseTransmission > 0.0){
    // No subsurface pass: the diffuse lobe already represents light scattered
    // through the medium (its colour carries KHR_materials_volume_scatter's
    // multiscatter albedo), so Beer-Lambert absorption applies only to the
    // specular transmission below.
    vec3 btdf = sampleEnvDiffuse(-N) * s.diffuseTransmissionColor * (1.0 - s.metallic) * ao ;
    base = mix(base, btdf, s.diffuseTransmission) ;
  }
  if(s.transmission > 0.0){
    // Specular BTDF through the surface (thin walled when thickness is 0),
    // tinted by base colour and attenuated by the volume.
    float tRough = effRoughness * sat1(ior * 2.0 - 2.0) ;
    // Refraction offset in rendered world units (authored x viewer fit scale).
    float thicknessWorld = thickness * (scene.params.x > 0.0 ? scene.params.x : 1.0) ;
    vec3 through ;
    if(dispersion > 0.0){
      float halfSpread = (ior - 1.0) * 0.025 * dispersion ;
      through = vec3(
        transmittedRadiance(N, V, thicknessWorld, max(ior - halfSpread, 1.0001), tRough).r,
        transmittedRadiance(N, V, thicknessWorld, ior, tRough).g,
        transmittedRadiance(N, V, thicknessWorld, ior + halfSpread, tRough).b) ;
    } else {
      through = transmittedRadiance(N, V, thicknessWorld, ior, tRough) ;
    }
    if(debugView==10){
      vec3 transmitted=max(vec3(0.),through*baseColor*s.volumeTransmittance*s.transmission*(1.-s.metallic));
      outColor=vec4(linearToSrgb(transmitted/(1.+transmitted)),1.);
      return;
    }
    base = mix(base, through * baseColor * s.volumeTransmittance * (1.0 - s.metallic), s.transmission) ;
  }
#endif
  vec3 ibl = base * (vec3(1.0) - FdEss * s.specularWeight) * s.sheenScale + specIbl ;
#ifndef NY_LIT_FAST
  if(dot(s.sheenColor, s.sheenColor) > 0.0){
    ibl += s.sheenColor * irradiance * sheenAlbedo(s.NoV, s.sheenRoughness) * ao ;
  }
#endif
#ifndef NY_LIT_FAST
  if(s.clearcoat > 0.0){
    float cNoV = max(dot(s.coatN, V), 1e-4) ;
    float coatRough = sqrt(s.coatAlpha) ;
    vec2 cab = envBrdf(coatRough, cNoV) ;
    float coatView = F_Schlick1(0.04, 1.0, cNoV) ;
    ibl = ibl * (1.0 - s.clearcoat * coatView) +
          s.clearcoat * sampleEnvSpec(reflect(-V, s.coatN), coatRough) * (0.04 * cab.x + cab.y) * ao ;
  }
#endif
  Lo += ibl ;

  // ------------------------------------------------------------ emissive
  vec3 emissive = unpackEmissive(pc.emissivePacked) ;
  bool emissiveSlotShared = extSpecularColorMap || extDiffuseTransmissionColor || extTransmissionMap || extDiffuseTransmissionMap ;
  bool constantEmission=(pc.emissiveUvXf1 & 0x80000000u) != 0u;
  if((emissiveIndex < 1024u || constantEmission) && !emissiveSlotShared){
    vec3 eTex = constantEmission ? srgbToLinear(unpackRgb8(pc.emissiveUvXf0)) : texture(texSamplers[nonuniformEXT(emissiveIndex)], emissiveUV).rgb ;
    // Kept from the original contract: a zero packed factor with a bound
    // emissive texture emits the texture as is.
    emissive = dot(emissive, emissive) <= 1e-12 ? eTex : eTex * emissive ;
  }

  // Rim emission (alpha word bit 2): the emissive colour lights only the
  // silhouette, strongest where the surface turns away from the eye. The
  // game sets it on the player for its outline glow.
  if((pc.alphaPacked & 4u) != 0u){
    float rim = 1.0 - sat1(s.NoV) ;
    float rim2 = rim * rim ;
    emissive *= rim2 * rim2 * 3.0 ;
  }
  vec3 color = max(Lo, vec3(0.0)) + emissive ;
  if(geometryPass==3){
    outColor = vec4(color/(1.0+color),1.0) ;
    return ;
  }
  vec3 radiance=color+glowRadiance();
#ifdef NY_VK_FOG_FAR
  // Finite fog far clamp: beyond the configured world distance the lit
  // surface reaches the fog color exactly. Geometry depth, emissive capture,
  // screen-space view-depth and UI/unlit paths keep their original encoding.
  float viewDistance=length(vWorldPos-NY_CAM_POS);
  float fogNear=NY_VK_FOG_FAR*NY_VK_FOG_NEAR_FRACTION;
  float fogT=clamp((min(viewDistance,NY_VK_FOG_FAR)-fogNear)/
      max(0.001,NY_VK_FOG_FAR-fogNear),0.0,1.0);
  radiance=mix(radiance,NY_VK_FOG_COLOR,fogT);
#endif
  outColor = vec4(displayEncode(radiance, gl_FragCoord.xy), baseAlpha) ;
#endif
}
#ifdef NY_SMALL_RASTER_SHADE
#include "rastertail.glsl"
#endif
#endif
