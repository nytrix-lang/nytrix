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
  vec2 depthSlope=vec2(dFdx(z),dFdy(z));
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
#ifndef NY_LIT_FAST
#include "portal.glsl"
vec4 effectColor(vec4 tint){
  float kind=floor((vUV.x+4.0)/8.0);
  if(kind<0.5){ return tint ; }
  if(kind==10.0) return portalPixel(int(vUV.y+0.5));
  if(kind==8.0 || kind==9.0){
    // Parallax shimmering portal veil shown while the destination warms up.
    bool toPark = kind < 8.5;
    vec2 p = vec2(vUV.x - (toPark ? 64.0 : 72.0), vUV.y - 1.5);
    vec3 Vp = normalize(NY_CAM_POS - vWorldPos);
    float r = length(p * vec2(0.95, 0.65));
    float swirl = fxFbm(vec3(p * 1.45 + Vp.xz * 0.45, (toPark ? 1.3 : 4.7) + Vp.y * 0.5));
    float ripple = fxNoise(vec3(p * 3.4 - Vp.xz * 0.7, 2.1));
    float rim = smoothstep(0.62, 1.05, r);
    float core = clamp(0.45 + 0.55 * swirl + 0.20 * (ripple - 0.5), 0.0, 1.0);
    vec3 baseCol = toPark
      ? mix(vec3(0.05, 0.26, 0.28), vec3(0.32, 0.72, 0.66), core)
      : mix(vec3(0.08, 0.14, 0.24), vec3(0.34, 0.52, 0.72), core);
    vec3 rimCol = toPark ? vec3(0.55, 0.98, 0.88) : vec3(0.62, 0.86, 1.0);
    vec3 col = mix(baseCol, rimCol, rim * 0.78) + rimCol * (pow(rim, 3.0) * 0.35 + 0.08 * ripple);
    return vec4(col, 0.94);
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
float viewDistance(int id, vec2 uv, ivec2 sz);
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
float cascadeVisibility(int cascade,vec3 world,vec3 geomNormal,vec3 L){
  int id=int(scene.shadowAtlas.x)-1;
  ivec2 full=ivec2(scene.shadowAtlas.yz);
  // Six rows of tiles: all three cascades at full size. A binary built
  // before that keeps a quarter size far tile (2*(2h+(h+3)/4) rows).
  int planeHeight=textureSize(texSamplers[nonuniformEXT(uint(id))],0).y/2;
  bool quarter=planeHeight!=3*full.y;
  ivec2 sz=cascade==2&&quarter?(full+3)/4:full;
  int row=cascade==0?0:cascade==1?full.y:2*full.y;
  mat4 lightVP=cascade==0?scene.shadowNearVP:cascade==1?scene.shadowMidVP:scene.sunVP;
  vec3 plane=sunPlane(world,geomNormal,L);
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
  return sunCascades(vWorldPos,geomNormal,L,depth,scene.shadowSplits);
}
float sunVisibility(vec3 geomNormal, vec3 L){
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
  float visibility = 0.0, sum = 0.0 ;
  for(int j=-1;j<=1;j++){
    for(int i=-1;i<=1;i++){
      ivec2 px = clamp(ivec2(center) + ivec2(i,j), ivec2(0), sz-1) ;
      vec2 offset = vec2(px) + 0.5 - center ;
      vec2 tent = max(vec2(1.5)-abs(offset),vec2(0)) ;
      float receiver = q.z + dot(slope,offset/vec2(sz)) ;
      visibility += tent.x*tent.y*step(receiver-0.34/float(min(sz.x,sz.y)),depthAt(id,px)) ;
      sum += tent.x*tent.y ;
    }
  }
  return visibility / sum ;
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
  int aoMethod=int(scene.shadowOptions.z);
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
#if !defined(NY_LIT_FAST) && !defined(NY_LIT_FLAT)
    if(vertexColorPrimary && (pc.alphaPacked & 0xffffu)==0xef02u && geometryPass==0){
      outColor=effectColor(baseTint) ;
      if(outColor.a<0.002){ discard ; }
      return ;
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
  vec2 solidDetail=vec2(1.0,0.0);
  if(solidMaterial){
    solidDetail=solidSurfaceDetail(solidKind);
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
    roughness=clamp(vUV.y+solidDetail.y,rubber ? .78 : metal ? .20 : .32,1.0);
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
  if(anisotropyStrength > 0.0){
    vec3 T ;
    vec3 B ;
    if(dot(vTangent.xyz, vTangent.xyz) > 1e-10){
      T = normalize(vTangent.xyz - N * dot(N, vTangent.xyz)) ;
      B = cross(N, T) * (vTangent.w < 0.0 ? -1.0 : 1.0) ;
    } else {
      vec2 duv1 = dFdx(baseUV) ;
      vec2 duv2 = dFdy(baseUV) ;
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
  if(debugView==1){outColor=vec4(N*0.5+0.5,1.0);return;}
  if(debugView==2){outColor=vec4(0.0,roughness,metallic,1.0);return;}
  vec4 screen = geometryPass==0 ? screenLight(Ngeom,V,true) : vec4(0,0,0,1);
  ao *= screen.a;
  if(debugView==4){outColor=vec4(linearToSrgb(screen.rgb/(1.0+screen.rgb)),1.0);return;}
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
    Lo += evalPunctual(s,L,scene.sunColor.rgb*scene.sun.w)*sunVisibility(Ngeom,L) ;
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
