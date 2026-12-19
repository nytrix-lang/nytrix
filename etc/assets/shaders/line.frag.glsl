#version 450
layout(location=0) in vec4 vColor;
layout(location=1) in vec2 vUV;
layout(location=2) in vec3 vNormal;
layout(location=3) flat in uint vTexIndex;
layout(location=0) out vec4 outColor;

void main(){
  float halfLen = max(vNormal.x, 0.0);
  float radius = max(vNormal.y, 0.5);
  vec2 nearest = vec2(clamp(vUV.x, -halfLen, halfLen), 0.0);
  vec2 delta = vUV - nearest;
  float dist = length(delta);
  // Analytic capsule normal in shape coordinates. The Euclidean screen
  // footprint keeps diagonal strokes as sharp as horizontal ones; fwidth
  // (the L1 sum of derivatives) otherwise widens diagonal AA by up to 41%.
  vec2 normal = dist > 0.00001 ? delta / dist : vec2(0.0, 1.0);
  vec2 grad = vec2(dot(normal, dFdx(vUV)), dot(normal, dFdy(vUV)));
  float pixel = max(length(grad), 0.001);
  float alpha = clamp(0.5 - (dist - radius) / pixel, 0.0, 1.0);
  if(alpha <= 0.0) discard;
  outColor = vec4(vColor.rgb, vColor.a * alpha);
}
