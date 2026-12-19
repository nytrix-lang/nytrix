#version 450
struct Triangle {
    ivec2 a; ivec2 b; ivec2 c;
    float za; float zb; float zc; uint rgba;
};
layout(std430,binding=0) readonly buffer Triangles { Triangle tri[]; };
layout(push_constant) uniform Params { uint width, height, first, count, pass, lequal; } pc;
layout(location=0) flat out vec4 color;
void main() {
    Triangle t=tri[gl_VertexIndex/3];
    int v=gl_VertexIndex%3;
    ivec2 p=v==0 ? t.a : (v==1 ? t.b : t.c);
    float z=v==0 ? t.za : (v==1 ? t.zb : t.zc);
    gl_Position=vec4(vec2(p)/128.0/vec2(pc.width,pc.height)-1.0,z,1.0);
    color=unpackUnorm4x8(t.rgba);
}
