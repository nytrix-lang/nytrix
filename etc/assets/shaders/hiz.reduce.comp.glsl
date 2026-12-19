#version 450

// Non-reversed D32 uses 0 near/1 far: use MAX. Reverse-Z uses 1 near/0 far:
// use MIN. In either case the furthest depth is conservative. Uncovered
// pixels must veto any claim of full occlusion.
layout(local_size_x=64) in;
layout(set=0,binding=0,std430) buffer DepthPyramid { uint words[]; } depth;
layout(push_constant) uniform Reduction {
    uint sourceOffset;
    uint targetOffset;
    uint sourceWidth;
    uint sourceHeight;
    uint targetWidth;
    uint targetHeight;
} params;

void main() {
    uint id = gl_GlobalInvocationID.x;
    if (id >= params.targetWidth*params.targetHeight) return;
    uint x = id % params.targetWidth;
    uint y = id / params.targetWidth;
    uint sx = 2u*x;
    uint sy = 2u*y;
#ifdef NY_VK_REVERSE_Z
    float furthest = 1.0;
#else
    float furthest = 0.0;
#endif
    for (uint dy=0u;dy<2u;++dy) {
        for (uint dx=0u;dx<2u;++dx) {
            uint cx = sx+dx, cy = sy+dy;
            if (cx>=params.sourceWidth || cy>=params.sourceHeight) continue;
            float d = uintBitsToFloat(depth.words[params.sourceOffset+cy*params.sourceWidth+cx]);
            if (!(d>=0.0 && d<=1.0)) {
#ifdef NY_VK_REVERSE_Z
                d=0.0;
#else
                d=1.0;
#endif
            }
#ifdef NY_VK_REVERSE_Z
            furthest=min(furthest,d);
#else
            furthest=max(furthest,d);
#endif
        }
    }
    depth.words[params.targetOffset+id] = floatBitsToUint(furthest);
}
