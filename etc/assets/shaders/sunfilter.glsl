// Orthographic sun. Pixel coordinates are local to the current tile.
// sunDepth is supplied by the backend (packed RGB, atlas or depth texture).
// Never extrapolate the receiver *away* from the light. At a concave
// corner that continuation runs under the floor and treats the floor as
// a blocker on the wall. Keep the uphill correction for self-shadowing.
float receiverDepth(float depth, vec2 gradient, vec2 offset) {
    return depth + min(dot(gradient,offset),0.0);
}

float sunCompare(int id, int row, vec2 size, vec2 p, vec2 center,
                 float depth, vec2 gradient) {
    vec2 px = clamp(p, vec2(0.0), size - 1.0);
    float z = receiverDepth(depth, gradient, px + 0.5 - center);
    return step(z, sunDepth(id, row, size, px));
}

float filteredSun(int id, int row, vec2 size, vec2 center, float depth,
                  vec2 gradient, float spread) {
    // Zero diameter: interpolate four binary comparisons. Keep the
    // sub-texel edge stable without the wider penumbra reconstruction.
    if (spread <= 0.0) {
        vec2 p = center - 0.5;
        vec2 a = floor(p), t = fract(p);
        float lo = mix(sunCompare(id,row,size,a,center,depth,gradient),
                       sunCompare(id,row,size,a+vec2(1,0),center,depth,gradient),t.x);
        float hi = mix(sunCompare(id,row,size,a+vec2(0,1),center,depth,gradient),
                       sunCompare(id,row,size,a+vec2(1,1),center,depth,gradient),t.x);
        return mix(lo,hi,t.y);
    }
    // A dense, sliding disc around the receiver doubles as both the
    // contact filter and the inner blocker search. Never skip the centre
    // when the outer search spans several metres in a distant cascade.
    float search = clamp(depth * spread * 0.5, 3.0, 18.0);
    float sum = 0.0, blockers = 0.0, visible = 0.0, weight = 0.0;
    for (int j=-3; j<=3; ++j) for (int i=-3; i<=3; ++i) {
        vec2 p = floor(center) + vec2(i,j);
        vec2 d = p + 0.5 - center;
        float w = 1.0 - dot(d,d)/9.0;
        if (w <= 0.0) continue;
        vec2 px = clamp(p,vec2(0),size-1.0);
        float gap = receiverDepth(depth,gradient,px+0.5-center)-sunDepth(id,row,size,px);
        w *= w;
        weight += w;
        visible += gap <= 0.0 ? w : 0.0;
        float hit = w * smoothstep(0.0,0.25,gap*spread);
        sum += hit*gap;
        blockers += hit;
    }
    // A separate ring finds tall casters beyond the contact disc. Opposed
    // pairs avoid a preferred diagonal. Fade it in as the search expands.
    bool enclosed = visible == 0.0;
    if (search > 3.0) {
        float fade = smoothstep(3.0,6.0,search);
        vec2 dir = vec2(0.92387953,0.38268343);
        for (int i=0; i<16; ++i) {
            float r = mix(2.5,search,i<8 ? 0.35 : 0.79);
            vec2 px = clamp(floor(center+dir*r),vec2(0),size-1.0);
            float gap = receiverDepth(depth,gradient,px+0.5-center)-sunDepth(id,row,size,px);
            enclosed = enclosed && gap > 0.0;
            float hit = fade*(i<8 ? 0.55 : 0.14)*smoothstep(0.0,0.25,gap*spread);
            sum += hit*gap;
            blockers += hit;
            dir = mat2(0.70710678,0.70710678,-0.70710678,0.70710678)*dir;
            if (i==7) dir=vec2(1.0,0.0);
        }
    }
    float contact = visible/max(weight,1e-6);
    float radius = min(sum*spread/max(blockers,1e-5),24.0)*smoothstep(0.015,0.32,blockers);
    // The entire contact kernel is already available, including on lit
    // ground where the old second pass was the largest redundant cost.
    if (radius <= 1.5) return contact;
    float extent = max(3.0,1.8+0.70*radius);
    // Only skip the wide kernel when the outer ring also lies in
    // shadow and encloses the footprint we would integrate.
    if (enclosed && extent <= mix(2.5,search,0.79)) return 0.0;
    int arm = int(min(5.0,ceil(extent)));
    float hop = max(1.0,extent/5.0), vis = 0.0, total = 0.0;
    for (int j=-arm; j<=arm; ++j) for (int i=-arm; i<=arm; ++i) {
        vec2 p = vec2(i,j)*hop;
        // Stagger the outer rows at large radii to break up parallel
        // bands. Keep the kernel symmetric and sub-texel weights smooth.
        p.x += 0.45*(hop-1.0)*sign(float(j))*float(abs(j)%2);
        vec2 px = floor(center+p), d = px+0.5-center;
        float w = 1.0-dot(d,d)/(extent*extent);
        if (w<=0.0) continue;
        w *= w;
        vis += w*sunCompare(id,row,size,px,center,depth,gradient);
        total += w;
    }
    return mix(contact,vis/max(total,1e-6),smoothstep(1.5,3.0,radius));
}
