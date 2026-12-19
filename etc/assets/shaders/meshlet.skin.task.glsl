#version 460
#extension GL_EXT_mesh_shader : require
layout(local_size_x=32) in;
layout(set=2,binding=0,std430) readonly buffer MeshWords { uint words[]; } data;
layout(set=3,binding=0,std430) readonly buffer DrawWords { uint words[]; } drawData;
layout(push_constant) uniform PC { mat4 vp; mat4 model; } pc;
taskPayloadSharedEXT uint meshletIDs[32];
float f(uint i) { return uintBitsToFloat(data.words[i]); }
vec3 f3(uint i) { return vec3(f(i),f(i+1u),f(i+2u)); }
vec4 boneColumn(uint j,uint col) {
    uint off=4u+j*16u+col*4u;
    return uintBitsToFloat(uvec4(drawData.words[off],drawData.words[off+1u],drawData.words[off+2u],drawData.words[off+3u]));
}
mat4 absMatrix(mat4 m) { return mat4(abs(m[0]),abs(m[1]),abs(m[2]),abs(m[3])); }
vec3 position(uint id,out vec3 magnitude) {
    vec3 p=f3(data.words[3]+id*16u);
    uint jo=data.words[4]+id*4u, wo=data.words[6]+id*4u;
    mat4 result=mat4(0), bounds=mat4(0);
    float sum=0;
    for(uint k=0;k<4;k++){
        float w=f(wo+k);
        uint j=data.words[jo+k];
        if(w>0.000001 && j<data.words[5]){
            mat4 m=mat4(boneColumn(j,0),boneColumn(j,1),boneColumn(j,2),boneColumn(j,3));
            result+=w*m;
            bounds+=w*absMatrix(m);
            sum+=w;
        }
    }
    if(sum<=0.000001){magnitude=abs(p); return p;}
    magnitude=((bounds/sum)*vec4(abs(p),1)).xyz;
    return ((result/sum)*vec4(p,1)).xyz;
}
bool taskVisible(uint id) {
    uint rec=data.words[0]+id*12u;
    uint vo=data.words[rec], vc=data.words[rec+2u];
    // Test actual deformed vertices, never the bind pose bounds. A whole
    // triangle can be rejected only when every vertex lies outside one
    // homogeneous clip plane. Nonfinite coordinates fail open.
    uint rejected=63u;
    mat4 av=absMatrix(pc.vp), am=absMatrix(pc.model);
    for(uint i=0u;i<vc;i++){
        uint vertex=data.words[data.words[1]+vo+i];
        vec3 magnitude;
        vec3 p=position(vertex,magnitude);
        vec4 clip=pc.vp*(pc.model*vec4(p,1));
        if(any(isnan(clip)) || any(isinf(clip))) { rejected=0u; break; }
        vec4 bound=av*(am*vec4(magnitude,1));
        float e=0.0001*(dot(bound,vec4(1))+1.0);
        uint outside=0u;
        if(clip.x < -clip.w-e) outside|=1u;
        if(clip.x > clip.w+e) outside|=2u;
        if(clip.y < -clip.w-e) outside|=4u;
        if(clip.y > clip.w+e) outside|=8u;
        if(clip.z < -e) outside|=16u;
        if(clip.z > clip.w+e) outside|=32u;
        rejected&=outside;
        if(rejected==0u) break;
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
