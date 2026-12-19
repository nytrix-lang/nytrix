#version 450
// Fixed-step integer simulation; each particle owns one state and six vertices.
layout(local_size_x=64) in;
layout(std430,binding=0) buffer State { uvec4 particles[]; };
layout(std430,binding=1) writeonly buffer Vertices { uint words[]; };
layout(push_constant) uniform Params { uint count; uint steps; } pc;
void main() {
    uint i=gl_GlobalInvocationID.x;
    if(i>=pc.count) return;
    uvec4 p=particles[i];
    for(uint step=0u;step<pc.steps;step++) {
        p.w=(p.w+1u)%16u;
        p.x=(p.x+p.z)%252u;
        p.y=(p.y+p.w)%252u;
    }
    particles[i]=p;
    const uvec2 corners[6]=uvec2[6](uvec2(0,0),uvec2(3,0),uvec2(3,3),uvec2(0,0),uvec2(3,3),uvec2(0,3));
    for(uint v=0u;v<6u;v++) {
        uint b=(i*6u+v)*16u;
        vec2 xy=vec2(p.xy+corners[v]+uvec2(1));
        words[b]=floatBitsToUint(xy.x);
        words[b+1]=floatBitsToUint(xy.y);
        words[b+2]=0u;
        words[b+3]=0u; words[b+4]=0u;
        words[b+5]=0xffffffffu;
        words[b+6]=0u; words[b+7]=0u; words[b+8]=0x3f800000u;
        words[b+9]=0x3f800000u; words[b+10]=0u; words[b+11]=0u; words[b+12]=0x3f800000u;
        words[b+13]=0u; words[b+14]=0u; words[b+15]=0u;
    }
}
