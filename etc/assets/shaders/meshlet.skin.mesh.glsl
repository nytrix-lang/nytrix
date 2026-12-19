#version 460
#extension GL_EXT_mesh_shader : require
layout(local_size_x=64) in;
layout(triangles,max_vertices=256,max_primitives=128) out;
layout(set=2,binding=0,std430) readonly buffer MeshWords { uint words[]; } data;
layout(set=3,binding=0,std430) readonly buffer DrawWords { uint words[]; } drawData;
layout(push_constant) uniform PC { mat4 vp; mat4 model; int isMask; } pc;
taskPayloadSharedEXT uint meshletIDs[32];
layout(location=0) out vec4 vColor[];
layout(location=1) out vec2 vUV[];
layout(location=2) out vec3 vNormal[];
layout(location=3) flat out uint vTexIndex[];
layout(location=4) out vec3 vWorldPos[];
layout(location=5) out vec4 vTangent[];
layout(location=6) out vec2 vUV2[];
layout(location=7) flat out int vPartIdx[];
float f(uint i) { return uintBitsToFloat(data.words[i]); }
vec2 f2(uint i) { return vec2(f(i),f(i+1u)); }
vec3 f3(uint i) { return vec3(f(i),f(i+1u),f(i+2u)); }
vec4 boneColumn(uint j,uint col) {
    uint off=4u+j*16u+col*4u;
    return uintBitsToFloat(uvec4(drawData.words[off],drawData.words[off+1u],drawData.words[off+2u],drawData.words[off+3u]));
}
mat4 skinMatrix(uint id,out bool hasWeights){
    uint jo=data.words[4]+id*4u, wo=data.words[6]+id*4u;
    mat4 m=mat4(0);
    float sum=0;
    for(uint k=0;k<4;k++){
        float w=f(wo+k);
        uint j=data.words[jo+k];
        if(w>0.000001 && j<data.words[5]){
            m+=w*mat4(boneColumn(j,0),boneColumn(j,1),boneColumn(j,2),boneColumn(j,3));
            sum+=w;
        }
    }
    hasWeights=sum>0.000001;
    return hasWeights?m/sum:mat4(1);
}
vec3 direction(mat3 m,vec3 source){
    vec3 d=m*source;
    float n=length(d);
    return n>0.000001 && n<1e30?d/n:source;
}
void main() {
    uint meshletID=meshletIDs[gl_WorkGroupID.x];
    uint rec=data.words[0]+meshletID*12u;
    uint vo=data.words[rec],to=data.words[rec+1u],vc=data.words[rec+2u],tc=data.words[rec+3u];
    SetMeshOutputsEXT(vc,tc);
    bool identity=(pc.isMask&2)!=0;
    mat3 m=mat3(pc.model);
    bool negDet=!identity && determinant(m)<0.0;
    mat3 normalMat=identity?mat3(1):transpose(inverse(m));
    for(uint i=gl_LocalInvocationIndex;i<vc;i+=64u){
        uint id=data.words[data.words[1]+vo+i];
        uint base=data.words[3]+id*16u;
        bool hasWeights;
        mat4 skin=skinMatrix(id,hasWeights);
        vec3 p=(skin*vec4(f3(base),1)).xyz;
        vec4 wp=pc.model*vec4(p,1);
        gl_MeshVerticesEXT[i].gl_Position=pc.vp*wp;
        vWorldPos[i]=wp.xyz;
        vColor[i]=unpackUnorm4x8(data.words[base+5u]);
        vUV[i]=f2(base+3u);
        vUV2[i]=f2(base+13u);
        vPartIdx[i]=0; // Scalar mesh draw; no MDI part index.
        vec3 n=f3(base+6u),t=f3(base+9u);
        // Loaded glTF's indexed CPU skin keeps authored tangents static and
        // only normalizes normals above its legacy nonzero threshold.
        // Standalone mesh skinning continues to transform both directions.
        bool sceneSkin=drawData.words[3]!=0u;
        if(hasWeights) {
            if(!sceneSkin || dot(n,n)>0.000001) n=direction(mat3(skin),n);
            if(!sceneSkin) t=direction(mat3(skin),t);
        }
        vNormal[i]=normalMat*n;
        float w=f(base+12u);
        if(hasWeights && !sceneSkin && determinant(mat3(skin))<0.0) w=-w;
        vTangent[i]=vec4(identity?t:m*t,negDet?-w:w);
        vTexIndex[i]=data.words[base+15u];
    }
    for(uint i=gl_LocalInvocationIndex;i<tc;i+=64u){
        uint packed=data.words[data.words[2]+to+i];
        gl_PrimitiveTriangleIndicesEXT[i]=uvec3(packed&255u,(packed>>8u)&255u,(packed>>16u)&255u);
    }
}
