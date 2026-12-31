#version 450
layout(location=0) in vec3 inPos ;
layout(location=1) in vec2 inUV ;
layout(location=2) in vec4 inColor ;
layout(location=3) in uint inTexIndex ;
layout(location=4) in vec3 inNormal ;
layout(push_constant) uniform PC {
   mat4 vp ;
   mat4 model ;
   int isMask ;
   int isUnlit ;
   uint baseColor ;
   uint material ;
   int viewportW ;
   int viewportH ;
   layout(offset = 152) float time ;
   layout(offset = 156) float rainbow ;
   layout(offset = 160) vec3 camPos ;
} pc ;
layout(location=0) out vec3 vDir ;
layout(location=1) flat out uint vTexIndex ;
layout(location=2) flat out vec2 weather;
layout(location=3) flat out float waterDepth;
layout(location=4) flat out uint moonTexIndex;
layout(location=5) flat out vec4 deckEye;
void main(){
   weather = inUV;
   // The procedural sky carries lunar material and optional island eye
   // depth in its otherwise unused model payload. Image skies use identity.
   waterDepth = pc.model[3].w<0. ? pc.model[0].x : -1.;
   moonTexIndex = pc.model[3].w<0. && pc.model[0].y>=0. ? uint(pc.model[0].y) : 0xffffu;
   // The block world adds its eye and weather: w is 0 elsewhere, 1 in the
   // open, 2 where snow falls, 3 under a roof.
   deckEye = pc.model[3].w<0. ? vec4(pc.model[1].xyz,pc.model[0].z) : vec4(0) ;
   vDir = inPos ;
   vTexIndex = inTexIndex ;
   gl_Position = (pc.vp * vec4(inPos, 1.0)).xyww ;
}
