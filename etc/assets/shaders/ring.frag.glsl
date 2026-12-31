#version 450
layout(location=0) in vec4 vColor ; layout(location=1) in vec2 vUV; layout(location=2) in vec3 vNormal; layout(location=3) flat in uint vTexIndex;
layout(location=0) out vec4 outColor ;
void main(){
  vec2 uv = vUV * 2.0 - 1.0 ;
  float d = length(uv) ;
  float fw = max(fwidth(d), 0.001) ;
  float outer_alpha = clamp((1.0 - d) / fw, 0.0, 1.0) ;
  float inner_ratio = vNormal.x ;
  float inner_alpha = clamp((d - inner_ratio) / fw, 0.0, 1.0) ;
  float alpha = outer_alpha * inner_alpha ;
  if(vNormal.z<0.){
    vec2 axis=vec2(cos(vNormal.y),sin(vNormal.y));
    vec2 q=vec2(dot(uv,axis),abs(dot(uv,vec2(-axis.y,axis.x))));
    float halfAngle=-vNormal.z;
    float cut=q.x*sin(halfAngle)-q.y*cos(halfAngle);
    alpha*=smoothstep(-.5,.5,cut/max(fwidth(cut),.0001));
  }
  if(alpha <= 0.0) discard ;
  float outA = vColor.a * alpha ;
  outColor = vec4(vColor.rgb, outA) ;
}
