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
  gl_Position = pcg.vp * wp ;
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
