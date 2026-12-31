// NY_GL_COMPAT (gl/inspect.ny, compat.frag.glsl) keeps only the display
// transform: no scene block, no packed prepass words.
#ifndef NY_GL_COMPAT
#ifdef NY_LIGHT_PREPASS_COMPUTE
layout(set=0, binding=3, std140) uniform SceneBlock {
#else
layout(set=1, binding=0, std140) uniform SceneBlock {
#endif
  vec4 lightPosType[8] ;
  vec4 lightColorRange[8] ;
  vec4 lightDirOuter[8] ;
  vec4 params ;          // fit scale, exposure in stops, tone curve, diagnostic view
  mat4 sunVP ;
  vec4 targets ;         // texture indices + 1, contact strength, emissive bloom
  vec4 sun ;             // direction toward source, intensity (-1 preserves file lights)
  vec4 sunColor ;        // RGB, overcast override
  vec4 probes ;          // opaque radiance index + 1, bounce gain, SSR enabled, view radius
  vec4 shadowOptions ;   // sun diameter, Hi-Z SSR atlas + 1, AO method + 4 * contact ray level, GIBS atlas + 1
  mat4 worldToVoxel ;
  vec4 voxelAtlas ;       // irradiance texture + 1, resolution, signed tiles per row (negative = mixed SSR), outgoing radiance texture + 1
  mat4 shadowNearVP ;
  mat4 shadowMidVP ;
  vec4 shadowSplits ;     // split depths, blend widths
  vec4 shadowAtlas ;      // texture + 1, original width, original height, signed mode
  uvec4 forwardInfo ;     // count, mode (0 legacy/1 clustered/2 full), active, flags (grid/debug)
  vec4 forwardMin ;
  vec4 forwardMax ;
  uvec4 forwardGlobal ;
  vec4 forwardExtra[360] ; // 120 additional lights: position/type, color/range, direction/outer
  uvec4 forwardCells[512] ; // 8 x 8 x 8 world-space cluster light masks
  uvec4 lightPrepass ; // lighting atlas, normal/roughness, depth (slots + 1), flags
  vec4 lightPrepassCamera ;
  mat4 lightPrepassVP ;
} scene ;

// Exact byte transport through the UNORM geometry captures. Octahedral
// normals use signed 12-bit coordinates; zero roughness marks no eligible
// surface. The depth capture retains all 32 IEEE bits (reciprocal clip W
// for perspective, hardware Z for orthographic projection).
vec4 lpPackWord(uint w){
  return vec4(w&255u,(w>>8u)&255u,(w>>16u)&255u,w>>24u)/255.0;
}
uint lpUnpackWord(vec4 v){
  uvec4 b=uvec4(round(v*255.0));
  return b.x|(b.y<<8u)|(b.z<<16u)|(b.w<<24u);
}
uint lpSurfaceWord(vec3 n,float r){
  n/=abs(n.x)+abs(n.y)+abs(n.z);
  vec2 p=n.xy;
  if(n.z<0.0){p=(1.0-abs(p.yx))*mix(vec2(-1),vec2(1),greaterThanEqual(p,vec2(0)));}
  uvec2 q=uvec2(ivec2(round(clamp(p,-1.0,1.0)*2047.0))+2048);
  return q.x|(q.y<<12u)|(uint(round(clamp(r,0.0,1.0)*255.0))<<24u);
}
vec3 lpNormal(uint w){
  vec2 p=(vec2(w&4095u,(w>>12u)&4095u)-2048.0)/2047.0;
  vec3 n=vec3(p,1.0-abs(p.x)-abs(p.y));
  if(n.z<0.0){n.xy=(1.0-abs(n.yx))*mix(vec2(-1),vec2(1),greaterThanEqual(n.xy,vec2(0)));}
  return normalize(n);
}
float lpRoughness(uint w){return float(w>>24u)/255.0;}
#endif
#ifndef NY_DISPLAY_PARAMS
#define NY_DISPLAY_PARAMS scene.params
#endif

const vec3 OVERCAST_RADIANCE = vec3(0.49,0.57,0.60) ;
vec3 linearToSrgb(vec3 c){
  c = max(c, vec3(0.0)) ;
  return mix(1.055 * pow(c,vec3(1.0 / 2.4)) - 0.055, 12.92*c, lessThanEqual(c,vec3(0.0031308))) ;
}
vec3 srgbToLinear(vec3 c){
  bvec3 cutoff = lessThanEqual(c, vec3(0.04045)) ;
  return mix(pow((c + vec3(0.055)) / 1.055, vec3(2.4)), c / 12.92, cutoff) ;
}
// Khronos PBR Neutral tone mapper.
vec3 neutralToneMap(vec3 color){
  const float startCompression = 0.8 - 0.04 ;
  const float desaturation = 0.15 ;
  float x = min(color.r, min(color.g, color.b)) ;
  float offset = x < 0.08 ? x - 6.25 * x * x : 0.04 ;
  color -= offset ;
  float peak = max(color.r, max(color.g, color.b)) ;
  if(peak < startCompression){ return max(color, vec3(0.0)) ; }
  const float d = 1.0 - startCompression ;
  float newPeak = 1.0 - d * d / (peak + d - startCompression) ;
  color *= newPeak / peak ;
  float g = 1.0 - 1.0 / (desaturation * (peak - newPeak) + 1.0) ;
  return mix(color, vec3(newPeak), g) ;
}
// Analytic approximation of Blender 5.3 AgX Base for sRGB. Neutral axis
// fitted in log2 from -10 to +6.5 stops relative to 18 percent grey.
// Matrices are column-major and fitted to the display transform.
vec3 agxDisplay(vec3 c){
  const mat3 inset = mat3(0.756167,0.077381,0.052075,
                          0.188949,0.818045,0.109819,
                          0.054884,0.104574,0.838106) ;
  const mat3 outset = mat3(1.284901,-0.115367,-0.092155,
                          -0.196920,1.125560,-0.144335,
                          -0.087981,-0.010193,1.236490) ;
  vec3 x = clamp((log2(max(inset*c,vec3(1e-6)))+4.22393)/8.25,-1.0,1.0) ;
  vec3 t = x*x ;
  vec3 even = (((-0.927942*t+2.283224)*t-2.115045)*t+1.014150)*t+0.239562 ;
  vec3 odd = (((-0.710129*t+1.531133)*t-0.856636)*t-0.326553)*t+0.858361 ;
  return clamp(outset*(even+x*odd),0.0,1.0) ;
}
vec3 displayTransform(vec3 c){
  c = max(vec3(0.0), c*exp2(NY_DISPLAY_PARAMS.y)) ;
  if(NY_DISPLAY_PARAMS.z>1.5){ return srgbToLinear(agxDisplay(c)) ; }
  if(NY_DISPLAY_PARAMS.z>0.5){
    // ACES filmic fit. Apply only to linear scene radiance, never GUI or text.
    return clamp((c*(2.51*c+0.03))/(c*(2.43*c+0.59)+0.14),0.0,1.0) ;
  }
  return neutralToneMap(c) ;
}
// Triangular-PDF Interleaved Gradient Noise (~1 LSB in 8-bit sRGB) to break
// smooth sky, fog, water and concrete banding before swapchain quantization.
float ignNoise(vec2 p){
  return fract(52.9829189*fract(dot(p,vec2(0.06711056,0.00583715))));
}
vec3 ditherSrgb8(vec3 srgb,vec2 fragCoord){
  float n=ignNoise(fragCoord)+ignNoise(fragCoord+vec2(5.588238,5.588238))-1.0;
  return clamp(srgb+vec3(n/255.0),0.0,1.0);
}
vec3 displayEncode(vec3 linear,vec2 fragCoord){
  return ditherSrgb8(linearToSrgb(displayTransform(linear)),fragCoord);
}
