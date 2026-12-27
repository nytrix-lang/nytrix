// The captured scene already has the destination projection and display
// transfer. Fetch exactly the corresponding fragment of the clipped view.
vec4 portalPixel(int imageIndex) {
    return vec4(texelFetch(texSamplers[nonuniformEXT(uint(imageIndex))],
                           ivec2(gl_FragCoord.xy), 0).rgb, 1.0);
}
