#version 450
#extension GL_EXT_nonuniform_qualifier : require
// Sample an RGBA virtual texture with a shared physical atlas, linear
// indirection, and an independent conventional mip tail.
layout(location=0) in vec4 vColor;
layout(location=1) in vec2 vUV;
layout(location=2) in vec3 vNormal;
layout(location=3) flat in uint vTexIndex;
layout(location=4) in vec4 vClip;
layout(location=0) out vec4 outColor;
layout(set=0, binding=0) uniform sampler2D texSamplers[4096];
layout(push_constant) uniform PC {
    layout(offset=128) vec4 uvBounds;
    layout(offset=144) uvec4 source; // physical atlas, table, tail, base extent
    layout(offset=160) uvec4 cache;  // base page grid, tail mip, atlas side, sRGB
} pc;

vec4 sampleLevel(vec2 uv, int level) {
    int grid = int(pc.cache.x);
    int offset = 0;
    for (int l=0; l<level && l<int(pc.cache.y); ++l) {
        offset += grid * grid;
        grid >>= 1;
    }
    // Missing pages walk to coarser authored mips. The pinned tail makes
    // every lookup valid, even with no physical cache pages loaded yet.
    for (int l=level; l<int(pc.cache.y); ++l) {
        vec2 texel = clamp(uv * float(grid * 128), vec2(0.0), vec2(float(grid * 128)));
        ivec2 page = min(ivec2(floor(texel / 128.0)), ivec2(grid - 1));
        int index = offset + page.y * grid + page.x;
        int tableWidth = int(pc.cache.x);
        vec4 entry = texelFetch(texSamplers[nonuniformEXT(pc.source.y)],
                                ivec2(index % tableWidth, 1 + index / tableWidth), 0);
        if (entry.a > 0.5) {
            ivec2 slot = ivec2(round(entry.rg * 255.0));
            vec2 local = texel - vec2(page * 128);
            vec2 physical = (vec2(slot * 130) + 1.0 + local) / float(pc.cache.z * 130u);
            // The one-texel authored gutter makes bilinear taps continuous
            // across logical page borders, regardless of atlas slot order.
            return textureLod(texSamplers[nonuniformEXT(pc.source.x)], physical, 0.0);
        }
        offset += grid * grid;
        grid >>= 1;
    }
    return textureLod(texSamplers[nonuniformEXT(pc.source.z)], uv,
                      float(max(0, level - int(pc.cache.y))));
}

vec3 linearToSrgb(vec3 c) {
    c = clamp(c, 0.0, 1.0);
    return mix(12.92*c, 1.055*pow(c, vec3(1.0/2.4))-0.055,
               greaterThan(c, vec3(0.0031308)));
}

void main() {
    vec2 uv = clamp(mix(pc.uvBounds.xy, pc.uvBounds.zw, vUV), 0.0, 1.0);
    vec2 texel = uv * float(pc.source.w);
    float footprint = max(length(dFdx(texel)), length(dFdy(texel)));
    float lod = clamp(log2(max(footprint, 1.0)), 0.0, log2(float(pc.source.w)));
    int lower = int(floor(lod));
    int upper = min(lower + 1, int(log2(float(pc.source.w))));
    // Hardware sRGB sampling decodes before filtering. The blend between
    // levels is also in linear space; only display-color output is encoded.
    vec4 c = mix(sampleLevel(uv, lower), sampleLevel(uv, upper), fract(lod));
    outColor = vec4(pc.cache.w != 0u ? linearToSrgb(c.rgb) : c.rgb, c.a);
}
