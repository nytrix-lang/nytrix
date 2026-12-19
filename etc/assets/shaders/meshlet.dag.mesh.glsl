#version 460
#extension GL_EXT_mesh_shader : require
layout(local_size_x=64) in;
layout(triangles,max_vertices=256,max_primitives=128) out;
layout(set=2,binding=0,std430) readonly buffer MeshWords { uint words[]; } data;
layout(set=2,binding=1,std430) readonly buffer VertexWords { uint words[]; } vertexData;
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
float f(uint i) { return uintBitsToFloat(vertexData.words[i]); }
vec2 f2(uint i) { return vec2(f(i),f(i+1u)); }
vec3 f3(uint i) { return vec3(f(i),f(i+1u),f(i+2u)); }
void main() {
    uint meshletID=meshletIDs[gl_WorkGroupID.x];
    uint rec=data.words[0]+meshletID*12u;
    uint vo=data.words[rec], to=data.words[rec+1u], vc=data.words[rec+2u], tc=data.words[rec+3u];
    SetMeshOutputsEXT(vc,tc);
    bool identity=(pc.isMask&2)!=0;
    mat3 m=mat3(pc.model);
    bool negDet=!identity && determinant(m)<0.0;
    mat3 normalMat=identity?mat3(1):transpose(inverse(m));
    uint level=data.words[data.words[4]+data.words[rec+7u]*12u+2u];
    for(uint i=gl_LocalInvocationIndex;i<vc;i+=64u){
        uint id=data.words[data.words[1]+vo+i];
        uint base=data.words[3]+id*16u;
        vec4 wp=pc.model*vec4(f3(base),1);
        gl_MeshVerticesEXT[i].gl_Position=pc.vp*wp;
        vWorldPos[i]=wp.xyz;
        vColor[i]=unpackUnorm4x8(vertexData.words[base+5u]);
        // Explicit diagnostic LOD colors; ordinary material is unchanged.
        if(drawData.words[3]!=0u) vColor[i]=level==0u?vec4(1,0,0,1):(level==1u?vec4(0,1,0,1):vec4(0,0,1,1));
        vUV[i]=f2(base+3u);
        vNormal[i]=normalMat*f3(base+6u);
        vec3 tangent=f3(base+9u);
        float w=f(base+12u);
        vTangent[i]=vec4(identity?tangent:m*tangent,negDet?-w:w);
        vUV2[i]=f2(base+13u);
        vPartIdx[i]=0; // Scalar mesh draw; no MDI part index.
        vTexIndex[i]=vertexData.words[base+15u];
    }
    for(uint i=gl_LocalInvocationIndex;i<tc;i+=64u){
        uint packed=data.words[data.words[2]+to+i];
        gl_PrimitiveTriangleIndicesEXT[i]=uvec3(packed&255u,(packed>>8u)&255u,(packed>>16u)&255u);
    }
}
