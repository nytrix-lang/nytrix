#version 450
#extension GL_GOOGLE_include_directive : require
#define NY_LIGHT_PREPASS_COMPUTE 1
#include "display.glsl"

// Material-independent light prepass. Four RGB sums factor the Schlick
// Fresnel term, leaving base color, F0/F90, dielectric weight and energy
// compensation to the normal material draw. No material color is baked.
layout(local_size_x=8,local_size_y=8) in;
layout(set=0,binding=0) uniform sampler2D normalRoughness;
layout(set=0,binding=1) uniform sampler2D packedDepth;
layout(set=0,binding=2,std430) writeonly buffer Lighting { vec4 values[]; } lighting;
layout(push_constant) uniform Params { mat4 invVP; vec4 camera; uvec4 flags; } pc;
const float PI=3.141592653589793;

void accumulate(vec3 N,vec3 V,float NoV,float alpha,vec3 L,vec3 irradiance,
                inout vec3 A,inout vec3 B,inout vec3 C,inout vec3 D){
    float NoL=dot(N,L);
    if(NoL<=0.0) return;
    vec3 H=normalize(L+V);
    float NoH=clamp(dot(N,H),0.0,1.0),VoH=clamp(dot(V,H),0.0,1.0);
    float k=1.0-VoH,k2=k*k;
    k=k2*k2*k;
    float a2=alpha*alpha;
    float d=NoH*NoH*(a2-1.0)+1.0;
    float gv=NoL*sqrt(NoV*NoV*(1.0-a2)+a2);
    float gl=NoV*sqrt(NoL*NoL*(1.0-a2)+a2);
    float DV=a2/(PI*d*d)*(gv+gl>0.0?0.5/(gv+gl):0.0);
    vec3 diffuse=irradiance*NoL;
    A+=diffuse*(1.0-k);
    B+=diffuse*k;
    C+=diffuse*(DV*(1.0-k));
    D+=diffuse*(DV*k);
}

void main(){
    ivec2 extent=textureSize(normalRoughness,0);
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    if(any(greaterThanEqual(p,extent))) return;
    uint idx=uint(p.x+p.y*extent.x), stride=uint(extent.x*extent.y);
    vec3 A=vec3(0),B=vec3(0),C=vec3(0),D=vec3(0);
    uint surface=lpUnpackWord(texelFetch(normalRoughness,p,0));
    bool valid=(surface>>24u)!=0u;
    if(valid){
        float z=uintBitsToFloat(lpUnpackWord(texelFetch(packedDepth,p,0)));
        vec2 ndc=(vec2(p)+0.5)/vec2(extent)*2.0-1.0;
        vec3 world;
        if(pc.flags.y!=0u){
            // Reciprocal clip W is much more precise than hardware depth
            // near the far plane. Reconstruct the eye and an unnormalized
            // world ray from the inverse projection at canonical far Z.
            vec3 eye=pc.invVP[2].xyz/pc.invVP[2].w;
            vec4 farH=pc.invVP*vec4(ndc.x,-ndc.y,1.0,1.0);
            world=eye+(farH.xyz-eye*farH.w)/z;
        }else{
            if(pc.flags.x!=0u) z=1.0-z;
            vec4 h=pc.invVP*vec4(ndc.x,-ndc.y,z,1.0);
            world=h.xyz/h.w;
        }
        vec3 N=lpNormal(surface),V=normalize(pc.camera.xyz-world);
        float NoV=max(dot(N,V),1e-4);
        float r=lpRoughness(surface),alpha=max(r*r,0.001);
        valid=!any(isnan(world))&&!any(isinf(world))&&!any(isnan(V))&&!any(isinf(V));
        if(valid){
            uint mode=scene.forwardInfo.y;
            bool clustered=mode==1u;
            int count=mode==0u?8:int(scene.forwardInfo.x);
            uvec4 mask=uvec4(0u);
            bool anyLight=false;
            if(clustered){
                mask=scene.forwardGlobal;
                if((scene.forwardInfo.w&1u)!=0u&&all(greaterThanEqual(world,scene.forwardMin.xyz))&&
                   all(lessThanEqual(world,scene.forwardMax.xyz))){
                    vec3 local=(world-scene.forwardMin.xyz)/(scene.forwardMax.xyz-scene.forwardMin.xyz);
                    ivec3 cell=clamp(ivec3(local*8.0),ivec3(0),ivec3(7));
                    mask|=scene.forwardCells[cell.x+8*(cell.y+8*cell.z)];
                }
                anyLight=scene.forwardInfo.z!=0u;
            }
            int word=0;
            for(int i=0;i<count;++i){
                int li=i;
                if(clustered){
                    while(word<4&&mask[word]==0u) ++word;
                    if(word==4) break;
                    li=32*word+findLSB(mask[word]);
                    mask[word]&=mask[word]-1u;
                }
                vec4 pos,col,dir;
                if(li<8){pos=scene.lightPosType[li];col=scene.lightColorRange[li];dir=scene.lightDirOuter[li];}
                else {int e=3*(li-8);pos=scene.forwardExtra[e];col=scene.forwardExtra[e+1];dir=scene.forwardExtra[e+2];}
                if(dot(col.rgb,col.rgb)<1e-8) continue;
                anyLight=true;
                vec3 L;
                float atten=1.0;
                if(pos.w<0.5){L=normalize(-dir.xyz);}
                else{
                    vec3 delta=pos.xyz-world;
                    float d2=max(dot(delta,delta),1e-8);
                    L=delta*inversesqrt(d2);
                    atten=1.0/d2;
                    if(col.w>0.0){float q=d2/(col.w*col.w);atten*=clamp(1.0-q*q,0.0,1.0);}
                    if(pos.w>1.5){
                        float inner=min(dir.w+0.1,1.0);
                        float t=clamp((dot(-L,normalize(dir.xyz))-dir.w)/max(inner-dir.w,1e-4),0.0,1.0);
                        atten*=t*t;
                    }
                }
                accumulate(N,V,NoV,alpha,L,col.rgb*atten,A,B,C,D);
            }
            if(!anyLight) accumulate(N,V,NoV,alpha,normalize(vec3(-0.40,0.82,0.42)),vec3(1.0,0.98,0.95),A,B,C,D);
        }
    }
    valid=valid&&!any(isnan(A+B+C+D))&&!any(isinf(A+B+C+D))&&
          all(greaterThanEqual(A+B+C+D,vec3(0.0)));
    // Three RGBA32F texels carry all twelve sums without half-float loss.
    // A negative sentinel forces the ordinary material loop on invalid data.
    lighting.values[idx]=valid?vec4(A,B.x):vec4(-1.0);
    lighting.values[idx+stride]=vec4(B.yz,C.xy);
    lighting.values[idx+2u*stride]=vec4(C.z,D);
}
