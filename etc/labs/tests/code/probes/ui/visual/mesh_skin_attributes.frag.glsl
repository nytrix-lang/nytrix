#version 450
// Test-only consumer of the complete production vertex/mesh interface.
layout(location=0) in vec4 vColor;
layout(location=1) in vec2 vUV;
layout(location=2) in vec3 vNormal;
layout(location=3) flat in uint vTexIndex;
layout(location=4) in vec3 vWorldPos;
layout(location=5) in vec4 vTangent;
layout(location=6) in vec2 vUV2;
layout(location=0) out vec4 outColor;
void main() {
    int stripe=int(gl_FragCoord.y)%5;
    if(stripe==0) outColor=vec4(vUV,vUV2);
    else if(stripe==1) outColor=vec4(vNormal*0.5+0.5,1.0);
    else if(stripe==2) outColor=vTangent*0.5+0.5;
    else if(stripe==3) outColor=vec4(vColor.rgb,float(vTexIndex&255u)/255.0);
    else outColor=vec4(vWorldPos*0.25+0.5,1.0);
}
