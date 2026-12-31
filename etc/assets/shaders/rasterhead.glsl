// Compute-stage inputs for the shared lit material implementation. Only
// opaque, untextured mesh materials are admitted by the draw dispatcher.
// Scene textures (IBL, shadows, screen lighting) retain their explicit LODs.
layout(local_size_x=64) in;
struct RasterTriangle { ivec2 a,b,c; float za,zb,zc; uint rgba; };
layout(std430,set=2,binding=0) readonly buffer RasterTriangles { RasterTriangle rasterTri[]; };
layout(std430,set=2,binding=1) buffer RasterPixels { uint rasterData[]; };
layout(std430,set=2,binding=2) readonly buffer RasterAttributes {
    uvec4 rasterHeader; // width, height, BGRA flag, reserved
    uint rasterVertex[]; // three original 64-byte vertices per triangle
};

vec4 vColor, vTangent, outColor, rasterFragCoord;
vec2 vUV, vUV2, rasterDepthSlope;
vec3 vNormal, vWorldPos;
uint vTexIndex;
bool rasterFrontFacing, rasterDiscard;
vec3 rasterWorldDx, rasterWorldDy, rasterNormalDx, rasterNormalDy;

#define gl_FragCoord rasterFragCoord
#define gl_FrontFacing rasterFrontFacing
#define discard { rasterDiscard=true; return; }
// Derivatives are evaluated at the hardware quad's two sample locations
// using the triangle's perspective interpolation, including helper pixels
// outside the primitive. No helper fragment invocations are necessary.
#define dFdx(x) rasterDx_##x
#define dFdy(x) rasterDy_##x
#define rasterDx_vWorldPos rasterWorldDx
#define rasterDy_vWorldPos rasterWorldDy
#define rasterDx_world rasterWorldDx
#define rasterDy_world rasterWorldDy
#define rasterDx_N rasterNormalDx
#define rasterDy_N rasterNormalDy
#define rasterDx_coatNormal rasterNormalDx
#define rasterDy_coatNormal rasterNormalDy
// Material textures are excluded before dispatch. These expressions are
// only present to compile the unreachable textured-material branches.
#define rasterDx_uv vec2(0)
#define rasterDy_uv vec2(0)
#define rasterDx_texel vec2(0)
#define rasterDy_texel vec2(0)
#define rasterDx_baseUV vec2(0)
#define rasterDy_baseUV vec2(0)
#define texture(s,u) textureLod(s,u,0.0)
#define main rasterShadeMaterial
