#version 450
layout(location=0) in vec3 inPos ;
layout(location=1) in vec2 inUV ;
layout(location=2) in vec4 inColor ;
layout(location=3) in uint inTexIndex ;
layout(location=4) in vec3 inNormal ;
layout(location=5) in vec4 inTangent ;
layout(location=6) in vec2 inUV2 ;
#ifdef NY_INSTANCE
layout(location=7) in vec4 instanceCol0 ;
layout(location=8) in vec4 instanceCol1 ;
layout(location=9) in vec4 instanceCol2 ;
layout(location=10) in vec4 instanceCol3 ;
#endif
// PCD packs camPos as three floats (not vec3) so the std430 push-constant
// layout keeps every later word at its historical byte offset: the renderer
// writes these words by offset, so 160/164/168/172... must not shift.
struct PCD { mat4 vp ; mat4 model; int isMask; int isUnlit; uint baseColor; uint material; int viewportW; int viewportH; uint bsdf4Packed; uint bsdf5Packed; float camPosX; float camPosY; float camPosZ; uint emissivePacked; uint emissiveTexIndex; uint baseTexIndex; uint alphaPacked; uint occlusionTexIndex; uint bsdf0Packed; uint bsdf1Packed; uint bsdf2Packed; uint bsdf3Packed; uint baseUvXf0; uint baseUvXf1; uint normalUvXf0; uint normalUvXf1; uint mrUvXf0; uint mrUvXf1; uint occlusionUvXf0; uint occlusionUvXf1; uint emissiveUvXf0; uint emissiveUvXf1; uint normalTexIndex; uint mrTexIndex; } ;
layout(push_constant, std430) uniform PCB { PCD pcg ; } ;
// Per-part draw data for the multi-draw-indirect static path. m[i] mirrors
// push-constant byte offset 128 + 4*i; the renderer leaves the global words
// (viewportW/H, camPos) at zero and the shader keeps the pushed globals.
struct PartData { mat4 model ; uint m[32] ; } ;
layout(set = 1, binding = 1, std430) readonly buffer PartDataBuf { PartData parts[] ; } ;
layout(location=0) out vec4 vColor ;
layout(location=1) out vec2 vUV ;
layout(location=2) out vec3 vNormal ;
layout(location=3) flat out uint vTexIndex ;
layout(location=4) out vec3 vWorldPos ;
layout(location=5) out vec4 vTangent ;
layout(location=6) out vec2 vUV2 ;
layout(location=7) flat out int vPartIdx ;
#if defined(NY_BLOCK_WORLD) && !defined(NY_BLOCK_VEIL)
// Leaves of the block world (kinds 15 to 19) stir in the wind. The field is
// smooth over the crown, so no seam opens between its faces.
vec3 plantMove(vec3 at,vec3 eye,float t){
  float front=.5+.5*sin(dot(at.xz,vec2(.115,.073))-t*1.15+1.6*sin(dot(at.xz,vec2(-.031,.052))+t*.21));
  float far=1.-smoothstep(90.,170.,length(at-eye));
  return far*(.25+.75*front*front)*vec3(.075*sin(t*1.7+dot(at,vec3(.9,.55,.7))),.035*sin(t*2.3+dot(at,vec3(-.6,.4,.8))),
                                        .065*sin(t*1.4+dot(at,vec3(.5,-.45,1.))));
}
#endif
void main(){
  vPartIdx = 0 ;
  uint baseTexIndex = pcg.baseTexIndex ;
  #ifdef NY_INSTANCE
  mat4 model = mat4(instanceCol0, instanceCol1, instanceCol2, instanceCol3) ;
  bool modelIdentityHint = false ;
  #else
  mat4 model = pcg.model ;
  bool modelIdentityHint = (pcg.isMask & 2) != 0 ;
  if((pcg.isMask & 0x10000000) != 0){
    vPartIdx = int(gl_InstanceIndex) ;
    // The SSBO carries the raw part model; the pushed model is the group
    // (scene/edit) transform, composed exactly like the scalar path does.
    model = pcg.model * parts[vPartIdx].model ;
    // Only the packed-material tangent flag is consumed by this stage.
    // The fragment stage reads the remaining per-part material words.
    baseTexIndex = parts[vPartIdx].m[13] ;
  }
  #endif
  vec4 wp = model * vec4(inPos, 1.0) ;
  vWorldPos = wp.xyz ;
#if defined(NY_BLOCK_WORLD) && !defined(NY_BLOCK_VEIL)
  // Climb high enough and the land closes into a globe under the eye: what
  // lies `r` metres away on the map lies `r` metres along its curve. Same
  // numbers as globe() in air.glsl and _on_globe in voxel/terrain.ny.
  int plant=int(inUV.x+.5);
  if(plant>14 && plant<20){
    float unit=max(length(model[0].xyz),1e-6);
    vec3 low=vec3(0.,model[3].y,0.);
    wp.xyz+=unit*plantMove((wp.xyz-low)/unit,(vec3(pcg.camPosX,pcg.camPosY,pcg.camPosZ)-low)/unit,float((pcg.alphaPacked>>8u)&65535u)/64.);
    vWorldPos=wp.xyz;
  }
  {
    float unit=max(length(model[0].xyz),1e-6),lift=model[3].y,k=smoothstep(400.,5000.,(pcg.camPosY-lift)/unit);
    if(k>0.){
      vec3 o=(wp.xyz-vec3(pcg.camPosX,lift,pcg.camPosZ))/unit;
      float r=length(o.xz),R=42000./k,a=min(r/R,2.4),h=sin(a*.5);
      wp.xz=vec2(pcg.camPosX,pcg.camPosZ)+o.xz/max(r,.001)*sin(a)*(R+o.y)*unit;
      wp.y=lift+(o.y*cos(a)-2.*R*h*h)*unit;
    }
  }
#endif
  gl_Position = pcg.vp * wp ;
#ifdef NY_BLOCK_VEIL
  gl_Position = vec4(inPos.xy,0.,1.) ;
#elif defined(NY_BLOCK_WORLD)
  // Reversed depth from the lens planes (renderer.block_view): no
  // difference of nearly equal numbers, so far ranges do not flicker.
  float nearPlane=uintBitsToFloat(pcg.bsdf1Packed), farPlane=uintBitsToFloat(pcg.bsdf2Packed) ;
  if(nearPlane>0.0) gl_Position.z = nearPlane*(farPlane-gl_Position.w)/(farPlane-nearPlane) ;
#endif
  gl_PointSize = 1.0 ;
  mat3 model3 = mat3(model) ;
  bool negDet = !modelIdentityHint && determinant(model3) < 0.0 ;
  mat3 normalMat = modelIdentityHint ? mat3(1.0) : transpose(inverse(model3)) ;
  vNormal = normalMat * inNormal ;
  vTangent = (baseTexIndex & 0x08000000u) != 0u ? inTangent : vec4(modelIdentityHint ? inTangent.xyz : (model3 * inTangent.xyz), negDet ? -inTangent.w : inTangent.w) ;
  vColor = inColor ;
  vUV = inUV ;
  vTexIndex = inTexIndex ;
  vUV2 = inUV2 ;
}
