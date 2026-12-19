#version 460
#extension GL_EXT_mesh_shader : require
layout(local_size_x=32) in;
layout(set=2,binding=0,std430) readonly buffer MeshWords { uint words[]; } data;
layout(set=2,binding=1,std430) readonly buffer VertexWords { uint words[]; } vertexData;
layout(set=3,binding=0,std430) readonly buffer DrawWords { uint words[]; } drawData;
#ifdef HIZ_DAG_DEPTH
layout(set=4,binding=0,std430) buffer CurrentDepth { uint words[]; } depth;
#endif
layout(push_constant) uniform PC { mat4 vp; mat4 model; } pc;
taskPayloadSharedEXT uint meshletIDs[32];
float f(uint i) { return uintBitsToFloat(data.words[i]); }
vec3 point(uint i) { return vec3(f(i),f(i+1u),f(i+2u)); }
float param(uint i) { return uintBitsToFloat(drawData.words[i]); }

// Evaluate the same conservative homogeneous bound as the CPU cut.
// Enlarge the error and rounding interval for float32 task arithmetic.
bool acceptable(uint node, mat4 matrix, mat4 magnitude) {
    uint rec=data.words[4]+node*12u;
    float error=f(rec+3u);
    if(error==0.0) return true;
    vec3 lo=point(rec+4u), hi=point(rec+8u);
    vec4 extent=vec4(max(abs(lo),abs(hi)),1.0);
    vec4 roundoff=(magnitude*extent)*0.000008+vec4(1e-30);
    float minw=1e30;
    vec2 maximum=vec2(0);
    for(uint c=0;c<8;c++) {
        vec3 p=mix(lo,hi,bvec3((c&1u)!=0u,(c&2u)!=0u,(c&4u)!=0u));
        vec4 clip=matrix*vec4(p,1);
        if(!(clip.w-roundoff.w>1e-8 && clip.z>roundoff.z && clip.w-clip.z>roundoff.w+roundoff.z)) return false;
        minw=min(minw,clip.w);
        maximum=max(maximum,abs(clip.xy));
    }
    minw-=roundoff.w;
    vec4 norm=abs(matrix[0])+abs(matrix[1])+abs(matrix[2]);
    float dw=error*norm.w+2.0*roundoff.w;
    vec2 pixels=(error*norm.xy+2.0*roundoff.xy+(maximum+roundoff.xy)/minw*dw)/minw*vec2(param(0),param(1))*0.5;
    return pixels.x+pixels.y<=param(2);
}

#ifdef HIZ_DAG_DEPTH
// The same conservative bounds test as the ordinary HZB task shader is
// appended by the renderer. Only the selected cut is tested against depth.
bool visible(uint rec);
#else
bool visible(uint rec) {
    vec3 lo=point(rec+4u), hi=point(rec+8u);
    uint rejected=63u;
    for(uint c=0;c<8;c++){
        vec3 p=mix(lo,hi,bvec3((c&1u)!=0u,(c&2u)!=0u,(c&4u)!=0u));
        vec4 clip=pc.vp*(pc.model*vec4(p,1.0));
        float e=0.00001*(dot(abs(clip),vec4(1))+1.0);
        uint outside=0u;
        if(clip.x < -clip.w-e) outside|=1u;
        if(clip.x > clip.w+e) outside|=2u;
        if(clip.y < -clip.w-e) outside|=4u;
        if(clip.y > clip.w+e) outside|=8u;
        if(clip.z < -e) outside|=16u;
        if(clip.z > clip.w+e) outside|=32u;
        rejected&=outside;
        if(rejected==0u) return true;
    }
    return rejected==0u;
}
#endif

bool taskVisible(uint id) {
    uint rec=data.words[0]+id*12u;
    uint group=data.words[rec+7u];
    mat4 matrix=pc.vp*pc.model;
    mat4 a=mat4(abs(pc.vp[0]),abs(pc.vp[1]),abs(pc.vp[2]),abs(pc.vp[3]));
    mat4 b=mat4(abs(pc.model[0]),abs(pc.model[1]),abs(pc.model[2]),abs(pc.model[3]));
    mat4 magnitude=a*b;
    if(!acceptable(group,matrix,magnitude)) return false;
    uint parent=data.words[data.words[4]+group*12u];
    // The highest acceptable ancestor owns the entire replacement.
    // Every cluster in a group makes exactly the same decision.
    for(uint i=0u;i<8u && parent!=0xffffffffu;i++){
        if(acceptable(parent,matrix,magnitude)) return false;
        parent=data.words[data.words[4]+parent*12u];
    }
    return parent==0xffffffffu && visible(rec);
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
