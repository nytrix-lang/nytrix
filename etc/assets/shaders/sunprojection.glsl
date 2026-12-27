float sunlight(vec3 L, vec3 worldPoint) {
    vec3 plane = cross(dFdx(worldPoint),dFdy(worldPoint));
    plane = dot(plane,plane)>1e-14 ? normalize(plane) : L;
    if (dot(plane,L)<0.0) plane = -plane;
    float facing = clamp(dot(plane,L),0.0,1.0);
    float extent = sunFilter.x;
    vec3 row = vec3(sunProjection[0].x,sunProjection[1].x,sunProjection[2].x);
    float texel = 2.0/(extent*max(length(row),1e-8));
    vec3 offset = plane*texel*(0.35+1.1*sqrt(1.0-facing*facing));
    vec3 p = (sunProjection*vec4(worldPoint+offset,1.0)).xyz;
    float edge = max(max(abs(p.x),abs(p.y)),abs(p.z));
    if (edge >= 1.0) return 1.0;
    p = p*0.5+0.5;
    // GL's depth span is four times its horizontal span.
    vec2 gradient = (mat3(sunProjection)*plane).xy * (0.125*texel/max(facing,0.12));
    float bias = (0.21+0.18*(1.0-facing))/(4.0*extent);
    float spread = tan(radians(0.5*sunFilter.y))*4.0*extent;
    float vis = filteredSun(0,0,vec2(extent),p.xy*extent,p.z-bias,gradient,spread);
    return mix(vis,1.0,smoothstep(0.91,1.0,edge));
}
