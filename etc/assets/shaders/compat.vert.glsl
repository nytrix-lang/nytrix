#version 120
varying vec3 n, world;
varying vec2 uv, reliefUV, aoUV;
void main() {
    gl_Position = ftransform();
    // The compatibility backend keeps view-projection in GL_PROJECTION.
    world = (gl_ModelViewMatrix * gl_Vertex).xyz;
    n = gl_NormalMatrix * gl_Normal;
    uv = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    reliefUV = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    aoUV = (gl_TextureMatrix[2] * gl_MultiTexCoord2).xy;
    gl_FrontColor = gl_Color;
    gl_BackColor = gl_Color;
}
