layout(set=1, binding=0, std140) uniform SceneBlock {
  vec4 lightPosType[8] ;
  vec4 lightColorRange[8] ;
  vec4 lightDirOuter[8] ;
  vec4 params ;          // fit scale, exposure in stops, tone curve, diagnostic view
  mat4 sunVP ;
  vec4 targets ;         // texture indices + 1, contact strength, emissive bloom
  vec4 sun ;             // direction toward source, intensity (-1 preserves file lights)
  vec4 sunColor ;        // RGB, overcast override
  vec4 probes ;          // opaque radiance index + 1, bounce gain, SSR enabled, view radius
  vec4 shadowOptions ;   // directional light angular diameter in degrees
  mat4 worldToVoxel ;
  vec4 voxelAtlas ;       // irradiance texture + 1, resolution, tiles per row, outgoing radiance texture + 1
} scene ;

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
  c = max(vec3(0.0), c*exp2(scene.params.y)) ;
  if(scene.params.z>1.5){ return srgbToLinear(agxDisplay(c)) ; }
  if(scene.params.z>0.5){
    // ACES filmic fit. Apply only to linear scene radiance, never GUI or text.
    return clamp((c*(2.51*c+0.03))/(c*(2.43*c+0.59)+0.14),0.0,1.0) ;
  }
  return neutralToneMap(c) ;
}
