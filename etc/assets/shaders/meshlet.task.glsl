#version 460
#extension GL_EXT_mesh_shader : require
layout(local_size_x=32) in;
layout(set=2,binding=0,std430) readonly buffer MeshWords { uint words[]; } data;
layout(push_constant) uniform PC { mat4 vp; mat4 model; } pc;
taskPayloadSharedEXT uint meshletIDs[32];

vec3 point(uint base) {
    return vec3(uintBitsToFloat(data.words[base]),uintBitsToFloat(data.words[base+1]),uintBitsToFloat(data.words[base+2]));
}

bool taskVisible(uint id) {
    uint rec = data.words[0] + id*12u;
    vec3 lo = point(rec+4u), hi = point(rec+8u);
    uint rejected = 63u;
    for (uint corner=0u; corner<8u; ++corner) {
        vec3 p = vec3((corner&1u)!=0u ? hi.x : lo.x,
                      (corner&2u)!=0u ? hi.y : lo.y,
                      (corner&4u)!=0u ? hi.z : lo.z);
        vec4 clip = pc.vp * (pc.model * vec4(p,1.0));
        float e = 0.00001 * (dot(abs(clip),vec4(1.0))+1.0);
        uint outside = 0u;
        if (clip.x < -clip.w-e) outside |= 1u;
        if (clip.x >  clip.w+e) outside |= 2u;
        if (clip.y < -clip.w-e) outside |= 4u;
        if (clip.y >  clip.w+e) outside |= 8u;
        if (clip.z < -e)        outside |= 16u;
        if (clip.z > clip.w+e) outside |= 32u;
        rejected &= outside;
        // Further corners can only clear bits, never restore a common
        // rejecting plane. Keep this meshlet as soon as the mask is empty.
        if (rejected == 0u) return true;
    }
    return rejected==0u;
}

shared uint accepted[32];
shared uint emitCount;
void main() {
    uint lane=gl_LocalInvocationIndex;
    uint id=gl_WorkGroupID.x*32u+lane;
    uint count=(data.words[1]-data.words[0])/12u;
    bool keep=false;
    if(id<count) keep=taskVisible(id);
    accepted[lane]=keep ? 1u : 0u;
    barrier();
    if(lane==0u){
        uint n=0u;
        for(uint i=0u;i<32u;++i){
            if(accepted[i]!=0u) meshletIDs[n++]=gl_WorkGroupID.x*32u+i;
        }
        emitCount=n;
    }
    barrier();
    EmitMeshTasksEXT(emitCount,1u,1u);
}
