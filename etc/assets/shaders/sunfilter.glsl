// Orthographic sun. Pixel coordinates are local to the current tile.
// sunDepth is supplied by the backend (packed RGB, atlas or depth texture).
float sunCompare(int id, int row, vec2 size, vec2 p, vec2 center,
                 float depth, vec2 gradient) {
    vec2 px = clamp(p, vec2(0.0), size - 1.0);
    float z = depth + dot(gradient, px + 0.5 - center);
    return step(z, sunDepth(id, row, size, px));
}

float filteredSun(int id, int row, vec2 size, vec2 center, float depth,
                  vec2 gradient, float spread) {
    // Estimate blocker distance with the same receiver plane used by PCF.
    // Always include the central texel so small contact shadows survive.
    float search = clamp(depth * spread * 0.5, 1.0, 8.0);
    float sum = 0.0, blockers = 0.0;
    if (spread > 0.0) for (int j=-1; j<=1; ++j) for (int i=-1; i<=1; ++i) {
        vec2 px = clamp(floor(center + vec2(float(i),float(j))*search), vec2(0.0), size-1.0);
        float gap = depth + dot(gradient, px + 0.5 - center) - sunDepth(id,row,size,px);
        sum += max(gap, 0.0);
        blockers += gap > 0.0 ? 1.0 : 0.0;
    }
    float radius = clamp(sum * spread / max(blockers,1.0), 0.0, 24.0);
    // A cubic B-spline at contact. As the penumbra grows, merge the
    // overlapping taps of a bilinear 3x3 tent into the same 4x4 footprint.
    // At radius 1 this is exactly the wider filter at unit spacing.
    if (radius <= 1.0) {
        vec2 p = center - 0.5;
        vec2 t = fract(p), u = 1.0 - t;
        vec2 weights[4];
        weights[0] = u*u*u;
        weights[1] = 4.0 - 6.0*t*t + 3.0*t*t*t;
        weights[2] = 4.0 - 6.0*u*u + 3.0*u*u*u;
        weights[3] = t*t*t;
        float widen = smoothstep(0.0,1.0,radius);
        weights[0] = mix(weights[0],1.5*u,widen);
        weights[1] = mix(weights[1],1.5*(1.0+u),widen);
        weights[2] = mix(weights[2],1.5*(1.0+t),widen);
        weights[3] = mix(weights[3],1.5*t,widen);
        float light = 0.0;
        for (int j=0; j<4; ++j) for (int i=0; i<4; ++i) {
            vec2 px = floor(p) + vec2(float(i),float(j)) - 1.0;
            light += weights[i].x * weights[j].y * sunCompare(id,row,size,px,center,depth,gradient);
        }
        return light / 36.0;
    }
    // Bilinear filtering of comparisons, never interpolated blocker depths.
    float vis = 0.0;
    float spacing = 1.0 + 0.7*(radius-1.0);
    for (int j=-1; j<=1; ++j) for (int i=-1; i<=1; ++i) {
        vec2 p = center - 0.5 + vec2(float(i),float(j))*spacing;
        vec2 a = floor(p), t = fract(p);
        float c00 = sunCompare(id,row,size,a,center,depth,gradient);
        float c10 = sunCompare(id,row,size,a+vec2(1,0),center,depth,gradient);
        float c01 = sunCompare(id,row,size,a+vec2(0,1),center,depth,gradient);
        float c11 = sunCompare(id,row,size,a+vec2(1,1),center,depth,gradient);
        vis += mix(mix(c00,c10,t.x),mix(c01,c11,t.x),t.y)
             * (i==0 ? 0.5 : 0.25) * (j==0 ? 0.5 : 0.25);
    }
    return vis;
}
